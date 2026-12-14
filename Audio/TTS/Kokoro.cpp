#include "../../Core/Security/Bridging/VolumeReader.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <onnxruntime/coreml_provider_factory.h>
#include <TargetConditionals.h>
#include <mutex>
#include <cmath>
#include <memory>
#include <string>

namespace {
struct Synth {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "DotVoice"};
    std::mutex lock;
    std::string loaded;
    std::unique_ptr<Ort::Session> session;
    bool cpu = false;

    void load(const char *path) {
        if (session && loaded == path) return;
        session.reset();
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
    int16_t *render(int64_t *ids, size_t n, float *style, float speed, size_t *count) {
        const char *names[] = {"input_ids","style","speed"};
        const char *out[] = {"waveform"};
        int64_t a[] = {1,static_cast<int64_t>(n)}, b[] = {1,256}, c[] = {1};
        auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator,OrtMemTypeDefault);
        Ort::Value inputs[] = {
            Ort::Value::CreateTensor(mem,ids,n,a,2),
            Ort::Value::CreateTensor(mem,style,256,b,2),
            Ort::Value::CreateTensor(mem,&speed,1,c,1)
        };
        auto result = session->Run(Ort::RunOptions{nullptr},names,inputs,3,out,1);
        auto length = result.front().GetTensorTypeAndShapeInfo().GetElementCount();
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
}

int16_t *VXVoice(const char *path,int64_t *ids,size_t n,float *style,float speed,size_t *count) {
    if (!path || n > 512 || n < 3 || !style || !count || !ids || !(speed >= .5 && speed <= 2)) return nullptr;
    try {
        auto &s = synth();
        std::lock_guard<std::mutex> guard(s.lock);
        for (;;) {
            try {
                s.load(path);
                return s.render(ids,n,style,speed,count);
            } catch (const Ort::Exception&) {
                s.session.reset();
                if (s.cpu) return nullptr;
                s.cpu = true;
            }
        }
    } catch (...) { return nullptr; }
}
