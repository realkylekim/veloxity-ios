// Embedded ZONOS3 Mini. Reuses the upstream KV generator, steering resolver
// and stateful ZAC decoder. No HTTP, command-line, or textnorm entry points.
#include "XyZonos.h"
#include "XyZonosGraph.h"
#include "ggml-cpu.h"
#include <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR
#include "ggml-metal.h"
#endif
#include "json.hpp"
#include "model-paths.h"
#include "zac.h"
#include "zonos3.h"
#include "zonos3-laci.h"
#include "zonos3-sampler.h"
#include "zonos3-steer.h"
#include "zonos3-text.h"

#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <stdexcept>

// The direct GGML path does not have a scheduler to reroute unsupported
// kernels. Check exactly the set of nodes the Metal encoder will submit.
ggml_status xyz_checked_graph_compute(ggml_backend_t backend, ggml_cgraph *graph) {
#if !TARGET_OS_SIMULATOR
    if (ggml_backend_is_metal(backend)) {
        const int count = ggml_graph_n_nodes(graph);
        for (int i = 0; i < count; ++i) {
            const auto *op = ggml_graph_node(graph, i);
            if (ggml_is_empty(op)) continue;
            switch (op->op) {
                case GGML_OP_NONE: case GGML_OP_RESHAPE: case GGML_OP_VIEW:
                case GGML_OP_TRANSPOSE: case GGML_OP_PERMUTE: continue;
                default: break;
            }
            if (!ggml_backend_supports_op(backend, op)) {
                std::fprintf(stderr, "ZONOS3: unsupported Metal operation %s\n", ggml_op_desc(op));
                return GGML_STATUS_FAILED;
            }
        }
    }
#endif
    return ggml_backend_graph_compute(backend, graph);
}

namespace {
#include "xy-alignment.h"
using JSON = nlohmann::json;
using Controls = std::map<std::string, double>;

void message(char *buffer, int capacity, const char *text) {
    if (buffer && capacity > 0) std::snprintf(buffer, size_t(capacity), "%s", text);
}

void require(bool ok, const char *reason) {
    if (!ok) throw std::runtime_error(reason);
}

struct Engine {
    zonos3_model model;
    zonos3_steer_bundle steering;
    zac_model codec;
    enum Activity { idle, speaking, cancelled };
    std::atomic<Activity> state{idle};

    ~Engine() {
        zac_free(codec);
        zonos3_model_free(model);
    }

    bool stopped() const { return state.load() == cancelled; }
    static bool abortGraph(void *user) { return static_cast<Engine *>(user)->stopped(); }

    void installCancellation(ggml_backend_t backend) {
        if (ggml_backend_is_cpu(backend)) ggml_backend_cpu_set_abort_callback(backend, abortGraph, this);
#if !TARGET_OS_SIMULATOR
        else if (ggml_backend_is_metal(backend)) ggml_backend_metal_set_abort_callback(backend, abortGraph, this);
#endif
    }
};

double number(const JSON &object, const char *key, double fallback) {
    if (!object.contains(key)) return fallback;
    const auto &value = object.at(key);
    require(value.is_number() && std::isfinite(value.get<double>()), "Invalid numeric option");
    return value.get<double>();
}

uint32_t integer(const JSON &object, const char *key, uint32_t fallback) {
    const double v = number(object, key, fallback);
    require(v >= 0 && v <= UINT32_MAX && v == std::floor(v), "Expected a non-negative integer");
    return uint32_t(v);
}

Controls controls(const JSON &source) {
    Controls values;
    if (!source.contains("controls")) return values;
    const auto &directions = source.at("controls");
    require(directions.is_object(), "Expected a control dictionary");
    for (auto it = directions.begin(); it != directions.end(); ++it) {
        require(it.value().is_number(), "Invalid steering dose");
        double dose = it.value().get<double>();
        require(std::isfinite(dose) && std::abs(dose) <= 64.0, "Steering dose out of range");
        values.emplace(it.key(), dose);
    }
    return values;
}

// Short text is a held, alignment-checked request, never a streaming
// request with extra words appended. The original utterance always leads.
struct ShortText {
    zonos3_laci::LaciHeads heads;
    int firstFillerToken;
};

bool pauseAvailable(const zonos3_tokenizer &tok, size_t index, double seconds) {
    // The release checkpoint records 0.2475 and 0.495 for its nominal
    // quarter- and half-second pause markers.
    return !tok.vocab.empty() && index < tok.pause_ids.size() && index < tok.pause_seconds.size()
        && std::abs(tok.pause_seconds[index] - seconds) < seconds * 0.02;
}

std::optional<ShortText> planShortText(const zonos3_model &model, const std::string &language,
                                       std::string &text) {
    const auto &tok = model.tok;
    const auto *spec = alignmentJSON(language);
    if (!spec || !pauseAvailable(tok, 1, 0.5)) return std::nullopt;
    const auto &reg = zonos3_short::registry();
    const auto key = language == "en" ? "en_us" : language == "zh" ? "cmn" :
                     language == "fr" ? "fr_fr" : language == "pt" ? "pt_br" : language;
    const auto filler = reg.fillers.find(key);
    if (filler == reg.fillers.end() || reg.n_codebooks != model.hp.n_codebooks ||
        reg.codebook_size != model.hp.codebook_size) return std::nullopt;
    int words = 0;
    bool inWord = false;
    for (char32_t c : utf8_to_u32(text)) {
        if (c >= 0xE000 && c <= 0xE00A) return std::nullopt;
        const bool space = is_py_space(c);
        if (!space && !inWord && ++words > reg.max_words) return std::nullopt;
        inWord = !space;
    }
    std::vector<int32_t> ids, tail, space;
    std::string error;
    if (!words || !zonos3_payload_ids(tok, text, ids, error) ||
        !zonos3_payload_ids(tok, filler->second, tail, error) ||
        ids.empty() || ids.size() * reg.max_ratio[1] > tail.size() * reg.max_ratio[0]) return std::nullopt;
    // SuperBPE splits at the pause. The shipped fillers start with either
    // one ASCII space or no whitespace. A merged leading space belongs to
    // the first word, but a standalone space token should be skipped.
    int first = 1 + int(ids.size()) + 1; // BOS, payload, U+E004
    if (filler->second.front() == ' ' && zonos3_payload_ids(tok, " ", space, error) &&
        space.size() == 1 && tail.front() == space.front()) ++first;
    auto heads = zonos3_laci::LaciHeads::parse(spec, language);
    require(!heads.heads.empty(), "No short-text alignment heads");
    text += reg.pause_marker + filler->second;
    return ShortText{std::move(heads), first};
}

struct Request {
    zonos3_sampling sampling;
    zonos3_prompt prompt;
    zonos3_steering steer;
    std::optional<ShortText> shortText;
    float cfg;
    int limit;

    Request(Engine &engine, const std::string &text, const char *path, const JSON &args) {
        const auto &model = engine.model;
        std::string reason;
        std::vector<float> speaker;
        require(path && *path, "Missing speaker embedding");
        if (!mp_load_speaker_embedding(path, speaker, reason)) throw std::runtime_error(reason);
        require(speaker.size() == model.hp.speaker_dim, "Speaker dimension mismatch");
        require(args.is_object(), "Expected a JSON object");
        // Both embeddings are bundled presets, siblings of the locale anchor.
        // Normalize before interpolation and restore the original norm so the
        // speaker prompt retains its trained activation scale.
        const std::string color = args.value("voiceColor", "");
        if (!color.empty()) {
            require(color.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-") ==
                    std::string::npos && color.size() > 14 && color.compare(color.size()-14, 14, ".embedding.npy") == 0, "Invalid speaker preset");
            const double mix = number(args, "mix", 0);
            require(mix >= 0 && mix <= 0.25, "Invalid speaker blend");
            const std::string anchor(path);
            const auto variant = anchor.substr(0, anchor.find_last_of('/') + 1) + color;
            if (variant != anchor && mix > 0) {
                std::vector<float> other;
                require(mp_load_speaker_embedding(variant.c_str(), other, reason) && other.size() == speaker.size(),
                        "Speaker color unavailable");
                auto norm = [](const std::vector<float> &data) {
                    double sum = 0;
                    for (double x : data) sum += x * x;
                    require(std::isfinite(sum) && sum > 1e-12, "Invalid speaker vector");
                    return std::sqrt(sum);
                };
                const auto base = norm(speaker), weight = mix * base / norm(other);
                for (size_t i = 0; i < speaker.size(); ++i)
                    speaker[i] = float((1. - mix) * speaker[i] + weight * other[i]);
                const auto gain = base / norm(speaker);
                for (float &x : speaker) x *= gain;
            }
        }
        std::vector<zonos3_control_span> spans;
        const auto characters = utf8_length(text);
        if (args.contains("spans")) {
            const auto &source = args.at("spans");
            require(source.is_array() && source.size() <= characters, "Invalid control span list");
            for (const auto &item : source) {
                const auto start = integer(item, "start", UINT32_MAX);
                const auto end = integer(item, "end", UINT32_MAX);
                require(start < end && end <= characters, "Control span is outside the normalized text");
                spans.push_back({int(start), int(end), controls(item)});
            }
        }
        cfg = float(number(args, "cfg", 1));
        require(std::isfinite(cfg) && cfg >= 0, "Invalid CFG scale");
        std::string payload = text;
        if (cfg == 1) shortText = planShortText(model, args.value("language", ""), payload);
        if (shortText) {
            spans.clear(); // only utterance-wide steering survives a LACI rollback
        } else if (args.value("endPause", false) && pauseAvailable(model.tok, 0, 0.25)) {
            const auto tail = utf8_to_u32(text).back();
            if (tail < 0xE003 || tail > 0xE00A) payload += u8"\uE003";
        }
        const double rate = number(args, "rate", 0);
        const double automatic = rate > 0 ? ZONOS3_FRAME_RATE * text.size() / (rate * characters)
                                          : ZONOS3_STEER_FRAMES_PER_CHAR;
        const double spanRate = number(args, "spanRate", automatic);
        require(spanRate > 0 && spanRate * characters < INT32_MAX, "Invalid span rate");
        std::optional<zonos3_steer_release_frames> release;
        if (!zonos3_steer_request_release(&engine.steering, NAN, NAN, NAN, ZONOS3_FRAME_RATE,
                                           release, reason) ||
            !zonos3_steer_resolve(engine.steering, controls(args), spans, int(characters), spanRate,
                                   &speaker, steer, reason, release ? &*release : nullptr))
            throw std::runtime_error(reason);

        zonos3_prompt_options opts;
        opts.speaker_embedding = speaker.data();
        opts.condition_buckets.assign(model.hp.cond_bucket_counts.begin(), model.hp.cond_bucket_counts.end());
        for (const char *key : {"loudness", "fmax", "rate"}) {
            if (!args.contains(key)) continue;
            const int i = zonos3_condition_index(model, std::strcmp(key, "rate") ? key : "speaking_rate");
            require(i >= 0, "Missing model conditioning row");
            const int bucket = zonos3_condition_bucket(model, i, number(args, key, 0));
            require(bucket >= 0, "Invalid model condition");
            opts.condition_buckets.at(i) = bucket;
        }
        if (!zonos3_build_prompt(model, payload, opts, prompt, &reason)) throw std::runtime_error(reason);
        const int remaining = int(model.hp.n_ctx_train) - prompt.n_rows;
        const int cap = std::min(remaining, zonos3_generation().max_frames);
        require(cap > int(model.hp.n_codebooks), "Split text into shorter utterances");
        const uint32_t frames = integer(args, "maxFrames", uint32_t(cap));
        require(frames > model.hp.n_codebooks, "Frame budget is shorter than the codec delay");
        limit = int(std::min(frames, uint32_t(cap)));
        sampling.seed = integer(args, "seed", 0);
        sampling.temperature = float(number(args, "temperature", sampling.temperature));
        require(std::isfinite(sampling.temperature) && sampling.temperature >= 0, "Invalid temperature");
        sampling.greedy = sampling.temperature == 0;
    }
};

struct Stream {
    Engine &engine;
    XYZPCM emit;
    void *context;
    zac_stream decoder;
    std::vector<int32_t> rows;
    std::vector<float> audio;
    const int prefill, channels;
    const float gain;
    size_t drop;
    int eos = -1;
    bool cancelled = false;
    bool failed = false;
    bool emitted = false;

    Stream(Engine &e, const zonos3_prompt &prompt, XYZPCM callback, void *user)
        : engine(e), emit(callback), context(user), rows(zonos3_prefill_codes(e.model, prompt)),
          prefill(prompt.prefill_frames), channels(e.codec.n_codebooks),
          gain(zac_output_gain(e.codec, -1)), drop(size_t(prefill) * zac_samples_per_frame(e.codec)) {}

    bool send() {
        if (engine.stopped()) return false;
        const size_t start = std::min(audio.size(), drop);
        drop -= start;
        if (start == audio.size()) return true;
        float *pcm = audio.data() + start;
        const int count = int(audio.size() - start);
        for (int i = 0; i < count; ++i) {
            pcm[i] *= gain;
            if (!std::isfinite(pcm[i])) { failed = true; return false; }
        }
        zonos3_soft_limit(pcm, count);
        emitted = true;
        cancelled = !emit(context, pcm, count);
        return !cancelled && !engine.stopped();
    }

    bool decode(int end, bool flush) {
        if (engine.stopped()) return false;
        if (emitted) audio.clear();
        if ((end > decoder.n_done &&
             !zac_stream_decode(engine.codec, decoder, rows.data(), int(rows.size() / channels), end, audio)) ||
            (flush && !zac_stream_flush(engine.codec, decoder, audio))) {
            failed = true;
            return false;
        }
        // ZAC's first partial prefix usually yields only half a hop after
        // the prefill and resampler delay. Starting playback on that fragment
        // starves the sink while the next nine codebooks arrive. Accumulate
        // it in the codec's append buffer, keeping all samples including tails.
        if (!flush && !emitted && audio.size() < drop + zac_samples_per_frame(engine.codec)) return true;
        return send();
    }

    // The delayed codebook at column c belongs to frame row-c. Match the
    // upstream prefix policy for the first frame. Later windows require all
    // residual codebooks, and each frame advances the same decoder only once.
    bool append(int index, const int32_t *row, int width) {
        if (engine.stopped()) return false;
        if (width != channels) { failed = true; return false; }
        rows.insert(rows.end(), row, row + width);
        const int height = prefill + index + 1;
        if (eos < 0) {
            for (int c = width - 1; c >= 0; --c) {
                if (row[c] == int(engine.model.hp.eoa_id)) {
                    eos = std::max(0, height - 1 - c);
                    break;
                }
            }
        }
        const auto &defaults = zonos3_generation();
        const int consumed = std::max(prefill, decoder.n_done);
        const bool partial = zac_partial_frames(engine.codec) &&
                             (!defaults.stream_codebooks_first_only || consumed == prefill);
        int ready = height + 1 - (partial ? defaults.stream_codebooks_default : width);
        if (eos >= 0) ready = std::min(eos, ready);
        const int need = std::min(4, 1 + consumed - prefill);
        return ready - consumed < need || decode(ready, false);
    }
};

// Single-slot adaptation of the upstream LACI scheduler. Hold every row
// across retries. Never fall through to ordinary streaming on a failed cut.
int shortPrefix(Engine &engine, const Request &request, Stream &stream) {
    const auto &model = engine.model;
    const auto &prompt = request.prompt;
    const auto &plan = *request.shortText;
    const int width = stream.channels + 1;
    const int base = prompt.n_rows - stream.prefill;
    zonos3_align_probe probe;
    require(zonos3_locate_text_span(model, prompt.ids.data(), prompt.n_rows, probe.text_start, probe.text_len)
            && plan.firstFillerToken < probe.text_len - 1, "Invalid short-text prompt");
    for (const auto &head : plan.heads.heads) probe.heads.push_back({head.layer, head.head});
    zonos3_laci::SessionParams params;
    params.heads = plan.heads;
    params.n_codebooks = stream.channels;
    params.seed = request.sampling.seed;
    params.max_tokens = request.limit;
    params.hold = true;
    params.short_text = plan.firstFillerToken;
    for (int r = base; r < prompt.n_rows; ++r)
        params.prefill_rows.emplace_back(prompt.ids.begin() + r * width, prompt.ids.begin() + (r + 1) * width);
    zonos3_laci::LaciSession session(std::move(params));
    struct Batch {
        zonos3_batch_ctx context;
        ~Batch() { zonos3_batch_free(context); }
    } batch;
    auto &ctx = batch.context;
    const bool steered = request.steer.hidden_active();
    require(zonos3_batch_init(ctx, model, 1, prompt.n_rows + request.limit,
                              steered ? request.steer.sources : std::vector<int>{}, {probe.text_len}),
            "Short-text alignment unavailable");
    std::vector<float> logits(size_t(stream.channels) * model.hp.audio_vocab);
    auto sampling = request.sampling;
    int budget = request.limit;
    for (;;) {
        if (engine.stopped()) return 0;
        const auto &history = session.stream();
        zonos3_slot slot;
        slot.index = 0;
        slot.active = true;
        slot.prefill = int(history.size());
        slot.n_past = base + slot.prefill;
        slot.probe = probe;
        auto applyMask = [&](const std::optional<zonos3_laci::Windows> &windows) {
            slot.probe.windows.clear();
            if (windows) for (const auto &w : *windows)
                slot.probe.windows.push_back({w.head.layer, w.head.head, w.lo, w.hi});
        };
        applyMask(session.probe_mask());
        std::vector<float> ids(prompt.ids.begin(), prompt.ids.begin() + base * width);
        zonos3_sampler sampler(sampling, model.hp);
        for (int i = 0; i < slot.prefill; ++i) {
            const auto &row = history[i];
            ids.insert(ids.end(), row.begin(), row.end());
            if (i >= stream.prefill) sampler.accept(std::vector<int>(row.begin(), row.end() - 1));
        }
        sampler.generated = 0;
        require(zonos3_batch_slot_prefill(ctx, 0, ids.data(), slot.n_past, prompt.cond, logits.data()),
                "Short-text prefill failed");
        zonos3_laci::ProbeControl ctl;
        ctl.text_len = probe.text_len;
        std::vector<int32_t> scratch;
        const float *source = logits.data();
        while (!slot.done) {
            if (engine.stopped()) return 0;
            if (slot.step > 0) {
                require(std::isfinite(slot.readout.centroid) && slot.readout.argmax >= 0 &&
                        slot.readout.argmax < probe.text_len, "Invalid alignment readout");
                session.on_step(ctl, slot.step, slot.readout.argmax, slot.readout.centroid);
                applyMask(ctl.mask);
            }
            sampler.stop_bias = float(session.stop_boost());
            scratch.clear();
            zonos3_slot_sample(model, slot, sampler, source, scratch, budget, {});
            std::optional<int> eos;
            if (slot.eos_frame >= 0) eos = std::max(0, slot.eos_frame - session.attempt_start());
            session.append(slot.next_ids, eos);
            if (ctl.stop || slot.done) break;
            if (steered) request.steer.delta_at(slot.prefill - stream.prefill + slot.step, slot.steer);
            require(zonos3_batch_step(ctx, {&slot}), "Short-text alignment failed");
            source = zonos3_batch_slot_logits(ctx, 0);
        }
        const auto retry = session.finish_attempt();
        if (!retry) break;
        sampling.seed = uint32_t(retry->seed.value_or(request.sampling.seed));
        budget = retry->max_tokens;
    }

    const auto &cut = session.end();
    const auto &rows = session.stream();
    require(cut && cut->second && (cut->first == "short_text" || cut->first == "short_text_forced"),
            "No safe short-text cut");
    const int end = *cut->second;
    require(end > stream.prefill && end + stream.channels - 1 <= int(rows.size()),
            "Incomplete short-text prefix");
    // Each codebook is delayed by its column index. Even the final residual
    // rows carry only prefix codes into ZAC. All later codes stay discarded.
    stream.rows.assign(size_t(end + stream.channels - 1) * stream.channels, model.hp.audio_pad_id);
    for (int f = 0; f < end; ++f)
        for (int k = 0; k < stream.channels; ++k)
            stream.rows[size_t(f + k) * stream.channels + k] = rows[f + k][k];
    return end;
}

int render(Engine &engine, const char *text, const char *path, const char *json, XYZPCM callback, void *user) {
    require(callback && text && *text, "Missing callback or normalized text");
    require(std::strlen(text) <= 32768, "Normalized text exceeds the model context");
    const auto args = json && *json ? JSON::parse(json) : JSON::object();
    Request request(engine, text, path, args);
    if (engine.stopped()) return 1;
    Stream stream(engine, request.prompt, callback, user);
    if (request.shortText) {
        const int end = shortPrefix(engine, request, stream);
        if (engine.stopped()) return 1;
        if (!stream.decode(end, true)) {
            if (engine.stopped() || stream.cancelled) return 1;
            throw std::runtime_error("Short-text decode failed");
        }
        require(stream.emitted, "No short-text speech samples generated");
        return 0;
    }
    stream.rows.reserve(size_t(stream.prefill + request.limit) * stream.channels);
    std::vector<int32_t> generated;
    int eos = -1;
    const int count = zonos3_generate(engine.model, request.prompt, request.limit, request.sampling,
        request.cfg, generated, eos, true, nullptr,
        [&](int index, const int32_t *row, int width) {
            // Do not unwind past upstream batch cleanup on a codec error.
            try { return stream.append(index, row, width); }
            catch (...) { stream.failed = true; return false; }
        }, &request.steer);
    if (engine.stopped() || stream.cancelled) return 1;
    require(count > 0 && !stream.failed, "ZONOS generation or audio decode failed");
    const int complete = stream.prefill + count - (stream.channels - 1);
    require(eos >= 0 && eos <= complete, "Speech frame budget exhausted before end of audio");
    const int end = eos;
    require(end > stream.prefill, "No speech frames generated");
    if (!stream.decode(end, true)) {
        if (engine.stopped() || stream.cancelled) return 1;
        throw std::runtime_error("ZAC flush failed");
    }
    require(stream.emitted, "No speech samples generated");
    return 0;
}
} // namespace

void *xyz_open(const char *backbone, const char *zac, const char *steer, int32_t gpu,
               char *error, int32_t capacity) {
    message(error, capacity, "");
    try {
        require(backbone && zac && steer, "Missing model path");
        auto engine = std::make_unique<Engine>();
#if TARGET_OS_SIMULATOR
        gpu = 0;
#endif
        // A registered Metal backend can exist without a usable device or
        // command queue. Fall back before allocating a second set of weights.
        if (!zonos3_model_load(engine->model, backbone, gpu != 0)) {
            require(gpu && zonos3_model_load(engine->model, backbone, false), "Cannot load ZONOS backbone");
        }
        std::string reason;
        if (!zonos3_steer_load(engine->steering, steer, engine->model, reason)) throw std::runtime_error(reason);
        if (!zac_load(engine->codec, zac, engine->model.is_gpu)) {
            zac_free(engine->codec);
            engine->codec = zac_model();
            require(engine->model.is_gpu && zac_load(engine->codec, zac, false), "Cannot load ZAC codec");
        }
        require(engine->codec.sample_rate == 44100 &&
                engine->codec.n_codebooks == int(engine->model.hp.n_codebooks) &&
                engine->codec.codebook_size == int(engine->model.hp.codebook_size), "Incompatible audio codec");
        engine->installCancellation(engine->model.backend);
        engine->installCancellation(engine->codec.backend);
        return engine.release();
    } catch (const std::exception &e) { message(error, capacity, e.what()); }
      catch (...) { message(error, capacity, "ZONOS initialization failed"); }
    return nullptr;
}

int32_t xyz_uses_metal(void *handle) {
    auto *engine = static_cast<Engine *>(handle);
    return engine && engine->model.is_gpu && engine->codec.is_gpu;
}

void xyz_cancel(void *handle) {
    if (!handle) return;
    Engine::Activity expected = Engine::speaking;
    static_cast<Engine *>(handle)->state.compare_exchange_strong(expected, Engine::cancelled);
}

void xyz_close(void *handle) { delete static_cast<Engine *>(handle); }

int32_t xyz_speak(void *handle, const char *text, const char *embeddingPath, const char *optionsJSON,
                  XYZPCM callback, void *context, char *error, int32_t capacity) {
    message(error, capacity, "");
    auto *engine = static_cast<Engine *>(handle);
    Engine::Activity expected = Engine::idle;
    if (!engine || !engine->state.compare_exchange_strong(expected, Engine::speaking)) {
        message(error, capacity, "ZONOS handle is unavailable");
        return -1;
    }
    int status = -1;
    try { status = render(*engine, text, embeddingPath, optionsJSON, callback, context); }
    catch (const std::exception &e) { message(error, capacity, e.what()); }
    catch (...) { message(error, capacity, "ZONOS inference failed"); }
    if (engine->state.exchange(Engine::idle) == Engine::cancelled) return 1;
    return status;
}
