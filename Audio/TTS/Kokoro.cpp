#include "../../Core/Security/Bridging/VolumeReader.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <onnxruntime/coreml_provider_factory.h>
#include <TargetConditionals.h>
#include <mutex>
#include <atomic>
#include <algorithm>
#include <cstdlib>
#include <unordered_map>
#include <cmath>
#include <memory>
#include <string>

namespace {
// Keep cancellation independent of the session mutex held by Run. A stale
// turn may interrupt only its own in-flight inference, never the next one.
struct Inference {
    Ort::RunOptions options;
    std::atomic<bool> cancelled{false};
};
std::mutex pendingLock;
std::unordered_map<uint64_t, Inference *> pending;
struct Registration {
    uint64_t ticket;
    explicit Registration(uint64_t token, Inference &run): ticket(token) {
        if (!ticket) return;
        std::lock_guard<std::mutex> lock(pendingLock);
        if (!pending.emplace(ticket, &run).second) {
            ticket = 0;
            run.cancelled = true;
        }
    }
    ~Registration() {
        if (!ticket) return;
        std::lock_guard<std::mutex> lock(pendingLock);
        pending.erase(ticket);
    }
};

struct Synth {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "DotVoice"};
    std::mutex lock;
    std::string loaded;
    std::unique_ptr<Ort::Session> session;
    // A bilingual turn alternates two graphs. Keep at most one idle graph
    // under the same session lock so a pressure callback cannot race Run.
    std::string alternatePath;
    std::unique_ptr<Ort::Session> alternate;
    bool cpu = false;

    void load(const char *path, bool keepAlternate) {
        if (!keepAlternate) alternate.reset();
        if (session && loaded == path) return;
        if (alternate && alternatePath == path) {
            session.swap(alternate);
            loaded.swap(alternatePath);
            return;
        }
        if (keepAlternate && session) {
            alternate = std::move(session);
            alternatePath = loaded;
        } else {
            session.reset();
        }
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
#if !TARGET_OS_SIMULATOR
        if (!cpu) Ort::ThrowOnError(OrtSessionOptionsAppendExecutionProvider_CoreML(
            options, COREML_FLAG_ONLY_ENABLE_DEVICE_WITH_ANE | COREML_FLAG_ONLY_ALLOW_STATIC_INPUT_SHAPES));
#endif
        session = std::make_unique<Ort::Session>(env,path,options);
        loaded = path;
    }
    int16_t *render(Inference &run, int64_t *ids, size_t n, float *style, float speed, size_t *count, int64_t *timing = nullptr) {
        const char *names[] = {"input_ids","style","speed"};
        const char *out[] = {"waveform",loaded.find("companion-en-timed-") != std::string::npos ? "/encoder/Gather_output_0" : "duration"};
        int64_t a[] = {1,static_cast<int64_t>(n)}, b[] = {1,256}, c[] = {1};
        auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator,OrtMemTypeDefault);
        Ort::Value inputs[] = {
            Ort::Value::CreateTensor(mem,ids,n,a,2),
            Ort::Value::CreateTensor(mem,style,256,b,2),
            Ort::Value::CreateTensor(mem,&speed,1,c,1)
        };
        if (run.cancelled) return nullptr;
        auto result = session->Run(run.options,names,inputs,3,out,timing ? 2 : 1);
        if (run.cancelled) return nullptr;
        if (timing) {
            auto shape = result[1].GetTensorTypeAndShapeInfo();
            if (shape.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64 || shape.GetElementCount() != n) return nullptr;
            const auto duration = result[1].GetTensorData<int64_t>();
            for (size_t i=0;i<n;i++) timing[i] = duration[i];
        }
        auto waveform = result.front().GetTensorTypeAndShapeInfo();
        if (waveform.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) return nullptr;
        auto length = waveform.GetElementCount();
        if (!length || length > 24000 * 90) return nullptr;
        auto data = result.front().GetTensorData<float>();
        auto pcm = static_cast<int16_t *>(malloc(length * sizeof(int16_t)));
        if (!pcm) return nullptr;
        float peak = 0;
        for (size_t i=0;i<length;i++) {
            if (!std::isfinite(data[i])) { free(pcm); return nullptr; }
            peak = std::max(peak,std::abs(data[i]));
            pcm[i] = static_cast<int16_t>(std::fmin(1,std::fmax(-1,data[i])) * 32767);
        }
        if (peak < 0.001f) { free(pcm); return nullptr; }
        *count = length;
        return pcm;
    }
};
Synth& synth() { static Synth s; return s; }
}

void VXUnloadVoice(void) {
    auto &s = synth();
    std::lock_guard<std::mutex> guard(s.lock);
    s.session.reset();
    s.alternate.reset();
}

void VXReleaseStandbyVoice(void) {
    auto &s = synth();
    std::lock_guard<std::mutex> guard(s.lock);
    s.alternate.reset();
}

void VXCancelSpeech(uint64_t ticket) {
    if (!ticket) return;
    try {
        std::lock_guard<std::mutex> guard(pendingLock);
        auto entry = pending.find(ticket);
        if (entry == pending.end()) return;
        entry->second->cancelled = true;
        entry->second->options.SetTerminate();
    } catch (...) {} // Completion is also gated on cancellation in Swift.
}

int16_t *VXRenderSpeech(uint64_t ticket, int keepAlternate, const char *path, int64_t *ids, size_t n,
                        float *style, float speed, size_t *count, int64_t *timing) {
    if (!path || n > 512 || n < 3 || !style || !count || !ids || !(speed >= .5 && speed <= 2)) return nullptr;
    *count = 0;
    try {
        Inference run;
        Registration registration(ticket, run);
        auto &s = synth();
        std::lock_guard<std::mutex> guard(s.lock);
        while (!run.cancelled) {
            try {
                s.load(path, keepAlternate != 0);
                return s.render(run,ids,n,style,speed,count,timing);
            } catch (const Ort::Exception&) {
                if (run.cancelled) return nullptr;
                s.session.reset();
                s.alternate.reset();
                if (s.cpu) return nullptr;
                s.cpu = true;
            }
        }
    } catch (...) {}
    return nullptr;
}

int16_t *VXVoice(const char *path, int64_t *ids, size_t n, float *style, float speed, size_t *count) {
    return VXRenderSpeech(0,0,path,ids,n,style,speed,count,nullptr);
}

int16_t *VXVoiceTimed(const char *path, int64_t *ids, size_t n, float *style, float speed, size_t *count, int64_t *timing) {
    if (!timing) return nullptr;
    return VXRenderSpeech(0,0,path,ids,n,style,speed,count,timing);
}
