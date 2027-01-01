#include "BlackBearBridge.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
constexpr size_t maxSamples = 12 * 16000;
constexpr size_t classes = 8192;
constexpr int radius = 16;
constexpr double pi = 3.141592653589793;

// Three normalized windowed-sinc phases for 16 -> 24 kHz, matching the
// OpenFormosa frontend. Zero-pad at the edges without shifting the timeline.
struct Filter {
    std::array<std::array<float, 2 * radius>, 3> weights{};
    Filter() {
        for (int phase = 0; phase < 3; ++phase) {
            const double offset = (2 * phase % 3) / 3.0;
            double total = 0;
            for (int i = 0; i < 2 * radius; ++i) {
                double x = offset + radius - 1 - i;
                double a = pi * 0.95 * x;
                double w = (a == 0 ? 1 : std::sin(a) / a) * (1 + std::cos(pi * x / radius));
                total += w;
                weights[phase][i] = float(w);
            }
            for (auto &value : weights[phase]) value = float(value / total);
        }
    }
};

Ort::SessionOptions cpuOptions() {
    Ort::SessionOptions options;
    options.SetExecutionMode(ExecutionMode::ORT_SEQUENTIAL);
    options.SetIntraOpNumThreads(2);
    options.SetInterOpNumThreads(1);
    options.AddConfigEntry("session.intra_op.allow_spinning", "0");
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
    options.DisableMemPattern();
    options.DisableCpuMemArena();
    return options;
}

// The WhisperStream request owns cancellation for this utterance. It can
// terminate ORT from the capture queue without waiting for the decoder lock.
struct AbortHook {
    VXWhisperRequest *request;
    Ort::RunOptions options;
    explicit AbortHook(VXWhisperRequest *token): request(token) {
        if (token && !VXWhisperBindCancellation(token, [](void *run) {
            try { static_cast<Ort::RunOptions *>(run)->SetTerminate(); } catch (...) {}
        }, &options)) throw std::runtime_error("Inactive speech request");
    }
    ~AbortHook() { VXWhisperUnbindCancellation(request); }
};
}

size_t VXBlackBearResample(const float *mono16, size_t count, float *mono24, size_t capacity) {
    if (!mono16 || !mono24 || !count || count > maxSamples) return 0;
    const size_t samples = (count * 3 + 1) / 2;
    if (samples > capacity) return 0;
    static const Filter filter;
    for (size_t t = 0; t < samples; ++t) {
        const int start = int(2 * t / 3) - radius + 1;
        const auto &taps = filter.weights[t % 3];
        const int end = std::min(2 * radius, int(count) - start);
        float sum = 0;
        for (int i = std::max(0, -start); i < end; ++i) sum += mono16[start+i] * taps[i];
        if (!std::isfinite(sum)) return 0;
        mono24[t] = std::clamp(sum, -1.0f, 1.0f);
    }
    return samples;
}

struct VXBlackBearSession {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "BlackBearFlash"};
    Ort::Session graph;
    explicit VXBlackBearSession(const char *path): graph(env, path, cpuOptions()) {
        Ort::AllocatorWithDefaultOptions allocator;
        if (graph.GetInputCount() != 1 || graph.GetOutputCount() != 1 ||
            std::string(graph.GetInputNameAllocated(0, allocator).get()) != "audio" ||
            std::string(graph.GetOutputNameAllocated(0, allocator).get()) != "logits")
            throw std::invalid_argument("Unexpected BlackBear graph");
        const auto input = graph.GetInputTypeInfo(0), output = graph.GetOutputTypeInfo(0);
        const auto x = input.GetTensorTypeAndShapeInfo(), y = output.GetTensorTypeAndShapeInfo();
        const auto shape = y.GetShape();
        if (x.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || x.GetDimensionsCount() != 2 ||
            y.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || shape.size() != 3 ||
            (shape[2] > 0 && shape[2] != int64_t(classes)))
            throw std::invalid_argument("Incompatible BlackBear dimensions");
    }
};

VXBlackBearSession *VXBlackBearOpen(const char *path) {
    if (!path || !*path) return nullptr;
    try { return new VXBlackBearSession(path); } catch (...) { return nullptr; }
}
void VXBlackBearClose(VXBlackBearSession *model) { delete model; }

int32_t VXBlackBearRun(VXBlackBearSession *model, const float *mono16, size_t count,
                       VXWhisperRequest *request, VXBlackBearFrame *frames, size_t capacity) {
    if (VXWhisperIsCancelled(request)) return -2;
    if (!model || !mono16 || !frames || !count || count > maxSamples) return -1;
    try {
        AbortHook abort(request);
        std::vector<float> wave((count * 3 + 1) / 2);
        if (!VXBlackBearResample(mono16, count, wave.data(), wave.size())) return -1;
        // The upstream graph includes the DFT, mel filters and Taiwan Mandarin
        // prompt. One partial mel frame follows the full 25 ms windows.
        const size_t melFrames = wave.size() < 600 ? 1 : (wave.size() - 600) / 240 + 2;
        const size_t rows = (melFrames + 1) / 2;
        if (rows > capacity) return -1;
        std::vector<float> logits(rows * classes);
        const int64_t inputDims[] = {1, int64_t(wave.size())};
        const int64_t outputDims[] = {1, int64_t(rows), int64_t(classes)};
        auto cpu = Ort::MemoryInfo::CreateCpu(OrtDeviceAllocator, OrtMemTypeDefault);
        auto input = Ort::Value::CreateTensor(cpu, wave.data(), wave.size(), inputDims, 2);
        auto output = Ort::Value::CreateTensor(cpu, logits.data(), logits.size(), outputDims, 3);
        const char *source = "audio", *sink = "logits";
        model->graph.Run(abort.options, &source, &input, 1, &sink, &output, 1);
        for (size_t i = 0; i < rows; ++i) {
            if (VXWhisperIsCancelled(request)) return -2;
            auto row = logits.data() + i * classes;
            auto winner = std::max_element(row, row + classes);
            if (!std::isfinite(*winner)) return -1;
            float confidence = 0;
            if (winner != row) {
                float denominator = 0;
                for (size_t j = 0; j < classes; ++j) denominator += std::exp(row[j] - *winner);
                if (!std::isfinite(denominator) || denominator < 1) return -1;
                confidence = 1 / denominator;
            }
            frames[i] = {int32_t(winner - row), confidence};
        }
        return int32_t(rows);
    } catch (...) { return VXWhisperIsCancelled(request) ? -2 : -1; }
}
