#include "CompanionWhisperBridge.h"
#include <whisper/whisper.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>
#include <new>
#include <string>
#include <vector>

struct VXWhisperRequest {
    std::atomic<bool> cancelled{false};
    std::mutex cancellationLock;
    void (*abortRun)(void *) = nullptr;
    void *abortContext = nullptr;
    std::string text;
    std::vector<VXWhisperToken> tokens;
};

VXWhisperRequest *VXWhisperCreate() {
    return new (std::nothrow) VXWhisperRequest;
}

void VXWhisperCancel(VXWhisperRequest *request) {
    if (!request) return;
    std::lock_guard<std::mutex> lock(request->cancellationLock);
    if (!request->cancelled.exchange(true) && request->abortRun) request->abortRun(request->abortContext);
}

int32_t VXWhisperIsCancelled(const VXWhisperRequest *request) {
    return request && request->cancelled.load();
}

int32_t VXWhisperBindCancellation(VXWhisperRequest *request, void (*abortRun)(void *), void *context) {
    if (!request || !abortRun) return 0;
    std::lock_guard<std::mutex> lock(request->cancellationLock);
    if (request->cancelled.load() || request->abortRun) return 0;
    request->abortRun = abortRun;
    request->abortContext = context;
    return 1;
}

void VXWhisperUnbindCancellation(VXWhisperRequest *request) {
    if (!request) return;
    std::lock_guard<std::mutex> lock(request->cancellationLock);
    request->abortRun = nullptr;
    request->abortContext = nullptr;
}

void VXWhisperDestroy(VXWhisperRequest *request) {
    delete request;
}

static bool aborted(void *opaque) {
    return static_cast<VXWhisperRequest *>(opaque)->cancelled.load(std::memory_order_relaxed);
}

void *VXCompanionWhisperOpen(const char *modelPath) {
    if (!modelPath) return nullptr;
    try {
        auto options = whisper_context_default_params();
        // Keep GPU residency available to the character and the text model.
        options.use_gpu = false;
        auto *context = whisper_init_from_file_with_params(modelPath, options);
        if (context && !whisper_is_multilingual(context)) {
            whisper_free(context);
            return nullptr;
        }
        return context;
    } catch (...) { return nullptr; }
}

void VXCompanionWhisperClose(void *context) {
    if (context) whisper_free(static_cast<whisper_context *>(context));
}

static void appendSegment(whisper_context *ctx, int segment, int durationMS, VXWhisperRequest &out) {
    const float silence = whisper_full_get_segment_no_speech_prob(ctx, segment);
    if (silence >= 0.8f) return;

    const auto firstByte = out.text.size();
    const auto firstToken = out.tokens.size();
    const auto segmentStart = whisper_full_get_segment_t0(ctx, segment);
    const auto segmentEnd = whisper_full_get_segment_t1(ctx, segment);
    float confidence = 0;
    const int count = whisper_full_n_tokens(ctx, segment);
    for (int i = 0; i < count; ++i) {
        const auto token = whisper_full_get_token_data(ctx, segment, i);
        if (token.id >= whisper_token_eot(ctx)) continue;
        const char *part = whisper_full_get_token_text(ctx, segment, i);
        if (!part || !*part) continue;
        const auto startByte = static_cast<int32_t>(out.text.size());
        out.text.append(part);
        // whisper.cpp timestamps use centiseconds. Some tokens lack a
        // timestamp; retain the enclosing segment range in that case.
        const auto start = token.t0 >= 0 ? token.t0 : segmentStart;
        const auto end = token.t1 >= start ? token.t1 : segmentEnd;
        const auto startMS = std::clamp<int64_t>(start * 10, 0, durationMS);
        const auto endMS = std::clamp<int64_t>(end * 10, startMS, durationMS);
        const float p = std::isfinite(token.p) ? std::clamp(token.p, 0.f, 1.f) : 0.f;
        confidence += p;
        out.tokens.push_back({startByte, static_cast<int32_t>(out.text.size()),
                              static_cast<int32_t>(startMS), static_cast<int32_t>(endMS), p});
    }
    if (silence >= 0.5f && confidence < 0.5f * (out.tokens.size() - firstToken)) {
        out.tokens.resize(firstToken);
        out.text.resize(firstByte);
    }
}

int32_t VXWhisperTranscribe(void *ref, VXWhisperRequest *request, const float *samples,
                            int32_t count, const char *prompt, int32_t threads, VXWhisperResult *result) {
    if (!ref || !request || !samples || !result || count < 4800 || count > 320000) return -1;
    if (aborted(request)) return 1;
    try {
        auto *context = static_cast<whisper_context *>(ref);
        auto options = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
        options.language = "auto";
        options.translate = false;
        options.no_context = true;
        options.initial_prompt = prompt && *prompt ? prompt : nullptr;
        options.print_progress = false;
        options.print_timestamps = false;
        options.print_realtime = false;
        options.print_special = false;
        options.no_timestamps = false;
        options.token_timestamps = true;
        options.suppress_blank = true;
        options.suppress_nst = true;
        options.temperature_inc = 0;
        options.greedy.best_of = 1;
        options.n_threads = std::clamp<int>(threads, 1, 4);
        options.abort_callback = aborted;
        options.abort_callback_user_data = request;
        options.encoder_begin_callback = [](whisper_context *, whisper_state *, void *data) {
            return !aborted(data);
        };
        options.encoder_begin_callback_user_data = request;
        const int status = whisper_full(context, options, samples, count);
        if (aborted(request)) return 1;
        if (status != 0) return -1;
        for (int i = 0; i < whisper_full_n_segments(context); ++i) {
            appendSegment(context, i, count / 16, *request);
        }
        result->text = request->text.c_str();
        result->language = whisper_lang_str(whisper_full_lang_id(context));
        result->tokens = request->tokens.data();
        result->count = static_cast<int32_t>(request->tokens.size());
        return 0;
    } catch (...) { return -1; }
}

char *VXCompanionWhisperDecode(void *ref, const float *samples, int32_t count) {
    VXWhisperRequest request;
    VXWhisperResult result{};
    if (VXWhisperTranscribe(ref, &request, samples, count, nullptr, 3, &result) != 0) return nullptr;
    return strdup(result.text);
}
