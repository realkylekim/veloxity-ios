#include "PrimeTTSBridge.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <string>

// PrimeTTS v2.1's FP32 VITS graph has a data-dependent output length.
// Keep a single CPU session. Avoid parking spin threads alongside ASR and LLM.
static constexpr const char *inputs[] = {
    "x", "tone", "lang", "x_lengths", "sid", "noise_scale", "length_scale"
};

struct VXPrimeModel {
    Ort::Env environment{ORT_LOGGING_LEVEL_ERROR, "Veloxity.PrimeTTS"};
    Ort::Session session{nullptr};
    std::string output;

    explicit VXPrimeModel(const char *path) {
        Ort::SessionOptions options;
        options.SetExecutionMode(ORT_SEQUENTIAL);
        options.SetIntraOpNumThreads(2);
        // Clause lengths vary. Avoid retaining an arena sized to the longest
        // utterance and a second, packed copy of the weights alongside g2pW.
        options.DisableCpuMemArena();
        options.DisableMemPattern();
        options.AddConfigEntry("session.disable_prepacking", "1");
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
        session = Ort::Session(environment, path, options);
    }

    bool compatible() {
        if (session.GetInputCount() != 7 || session.GetOutputCount() != 1) return false;
        Ort::AllocatorWithDefaultOptions allocator;
        unsigned found = 0;
        for (size_t i = 0; i < 7; ++i) {
            auto name = session.GetInputNameAllocated(i, allocator);
            unsigned slot = 0;
            while (slot < 7 && std::strcmp(inputs[slot], name.get())) ++slot;
            if (slot == 7 || (found & (1u << slot))) return false;
            found |= 1u << slot;
            auto type = session.GetInputTypeInfo(i);
            auto tensor = type.GetTensorTypeAndShapeInfo();
            auto shape = tensor.GetShape();
            auto expected = slot < 5 ? ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64 : ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT;
            if (tensor.GetElementType() != expected || shape.size() != (slot < 3 ? 2u : 1u) ||
                (shape[0] != 1 && shape[0] != -1)) return false;
        }
        output = session.GetOutputNameAllocated(0, allocator).get();
        auto type = session.GetOutputTypeInfo(0);
        return type.GetTensorTypeAndShapeInfo().GetElementType() == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT;
    }
};

struct VXPrimeRequest {
    Ort::RunOptions options;
    std::atomic<bool> cancelled{false};
    Ort::Value output{nullptr};
};

VXPrimeModel *VXPrimeOpen(const char *path) {
    if (!path || !*path) return nullptr;
    try {
        auto model = std::make_unique<VXPrimeModel>(path);
        return model->compatible() ? model.release() : nullptr;
    } catch (...) { return nullptr; }
}

void VXPrimeClose(VXPrimeModel *model) { delete model; }

VXPrimeRequest *VXPrimeCreateRequest() {
    try { return new VXPrimeRequest; } catch (...) { return nullptr; }
}

void VXPrimeCancel(VXPrimeRequest *request) {
    if (!request) return;
    request->cancelled = true;
    try { request->options.SetTerminate(); } catch (...) {}
}

void VXPrimeRelease(VXPrimeRequest *request) { delete request; }

const float *VXPrimeRender(VXPrimeModel *model, VXPrimeRequest *request,
                           int64_t *phones, int64_t *tones, int64_t *languages,
                           size_t length, int64_t speaker, float durationScale,
                           size_t *sampleCount) {
    if (!sampleCount) return nullptr;
    *sampleCount = 0;
    if (!model || !request || request->cancelled || !phones || !tones || !languages ||
        length < 3 || length > 257 || length % 2 == 0 || speaker < 0 || speaker > 2 ||
        !std::isfinite(durationScale) || durationScale < 0.5f || durationScale > 2.f) return nullptr;
    for (size_t i = 0; i < length; ++i) {
        bool blank = i % 2 == 0;
        if (languages[i] != 0 || (blank && (phones[i] || tones[i])) ||
            (!blank && (phones[i] < 3 || phones[i] > 86 || (phones[i] > 40 && phones[i] < 80))) ||
            tones[i] < 0 || tones[i] > 5) return nullptr;
    }
    try {
        int64_t n = static_cast<int64_t>(length);
        int64_t sequence[] = {1, n}, scalar[] = {1};
        float noise = 0.667f;
        auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        Ort::Value arguments[] = {
            Ort::Value::CreateTensor(mem, phones, length, sequence, 2),
            Ort::Value::CreateTensor(mem, tones, length, sequence, 2),
            Ort::Value::CreateTensor(mem, languages, length, sequence, 2),
            Ort::Value::CreateTensor(mem, &n, 1, scalar, 1),
            Ort::Value::CreateTensor(mem, &speaker, 1, scalar, 1),
            Ort::Value::CreateTensor(mem, &noise, 1, scalar, 1),
            Ort::Value::CreateTensor(mem, &durationScale, 1, scalar, 1)
        };
        const char *output = model->output.c_str();
        auto values = model->session.Run(request->options, inputs, arguments, 7, &output, 1);
        if (request->cancelled) return nullptr;
        request->output = std::move(values.front());
        auto info = request->output.GetTensorTypeAndShapeInfo();
        auto count = info.GetElementCount();
        if (count == 0 || count > 16000 * 24 || info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
            return nullptr;
        auto data = request->output.GetTensorData<float>();
        float peak = 0;
        for (size_t i = 0; i < count; ++i) {
            if (!std::isfinite(data[i])) return nullptr;
            peak = std::max(peak, std::abs(data[i]));
        }
        if (peak < 0.001f || request->cancelled) return nullptr;
        *sampleCount = count;
        return data;
    } catch (...) { return nullptr; }
}
