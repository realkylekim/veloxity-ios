#include "MandarinG2PWBridge.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
constexpr const char *ports[] = {"input_ids", "token_type_ids", "attention_mask",
                                 "phoneme_mask", "char_ids", "position_ids"};
constexpr size_t maxBatch = 4;
constexpr size_t maxWidth = 34; // 32 context characters plus [CLS], [SEP]

Ort::SessionOptions cpuOptions() {
    Ort::SessionOptions options;
    options.SetExecutionMode(ExecutionMode::ORT_SEQUENTIAL);
    options.SetIntraOpNumThreads(2);
    options.SetInterOpNumThreads(1);
    options.AddConfigEntry("session.intra_op.allow_spinning", "0");
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
    options.DisableCpuMemArena();
    options.DisableMemPattern();
    return options;
}
}

struct VXMandarinG2PWSession {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "MandarinG2PW"};
    Ort::Session graph;
    size_t labels;
    std::string output;

    VXMandarinG2PWSession(const char *path, size_t count)
        : graph(env, path, cpuOptions()), labels(count) {
        Ort::AllocatorWithDefaultOptions allocator;
        if (graph.GetInputCount() != std::size(ports) || !graph.GetOutputCount())
            throw std::invalid_argument("Unexpected g2pW graph");
        // INT8 describes the weights. BERT indices and the phoneme mask
        // retain their original int64 and float32 element types.
        for (size_t i = 0; i < std::size(ports); ++i) {
            auto name = graph.GetInputNameAllocated(i, allocator);
            auto port = std::find(std::begin(ports), std::end(ports), std::string(name.get()));
            if (port == std::end(ports)) throw std::invalid_argument("Unexpected g2pW input");
            size_t index = port - std::begin(ports);
            auto info = graph.GetInputTypeInfo(i);
            auto tensor = info.GetTensorTypeAndShapeInfo();
            auto dims = tensor.GetShape();
            auto type = index == 3 ? ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT : ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64;
            if (tensor.GetElementType() != type || dims.size() != (index >= 4 ? 1 : 2) ||
                (index == 3 && dims[1] > 0 && size_t(dims[1]) != labels))
                throw std::invalid_argument("Incompatible g2pW input");
        }
        auto info = graph.GetOutputTypeInfo(0);
        auto tensor = info.GetTensorTypeAndShapeInfo();
        auto dims = tensor.GetShape();
        if (tensor.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || dims.size() != 2 ||
            (dims[1] > 0 && size_t(dims[1]) != labels))
            throw std::invalid_argument("Incompatible g2pW labels");
        output = graph.GetOutputNameAllocated(0, allocator).get();
    }
};

VXMandarinG2PWSession *VXMandarinG2PWOpen(const char *path, size_t labelCount) {
    if (!path || !*path || !labelCount || labelCount > 8192) return nullptr;
    try { return new VXMandarinG2PWSession(path, labelCount); }
    catch (...) { return nullptr; }
}

void VXMandarinG2PWClose(VXMandarinG2PWSession *model) { delete model; }

int VXMandarinG2PWRun(VXMandarinG2PWSession *model, size_t batch, size_t width,
                     size_t labelCount, int64_t *ids, const int64_t *lengths,
                     int64_t *characters, int64_t *positions, float *masks, float *probabilities) {
    if (!model || !ids || !lengths || !characters || !positions || !masks || !probabilities ||
        !batch || batch > maxBatch || width < 3 || width > maxWidth || model->labels != labelCount)
        return 0;
    try {
        const int64_t tokens[] = {int64_t(batch), int64_t(width)};
        const int64_t readings[] = {int64_t(batch), int64_t(labelCount)};
        std::array<int64_t, maxBatch * maxWidth> segments{}, attention{};
        for (size_t i = 0; i < batch; ++i) {
            if (lengths[i] < 3 || lengths[i] > tokens[1] || characters[i] < 0 ||
                positions[i] < 1 || positions[i] >= lengths[i] - 1) return 0;
            std::fill_n(attention.data() + i * width, lengths[i], 1);
        }
        auto mem = Ort::MemoryInfo::CreateCpu(OrtDeviceAllocator, OrtMemTypeDefault);
        Ort::Value inputs[] = {
            Ort::Value::CreateTensor(mem, ids, batch * width, tokens, 2),
            Ort::Value::CreateTensor(mem, segments.data(), batch * width, tokens, 2),
            Ort::Value::CreateTensor(mem, attention.data(), batch * width, tokens, 2),
            Ort::Value::CreateTensor(mem, masks, batch * labelCount, readings, 2),
            Ort::Value::CreateTensor(mem, characters, batch, tokens, 1),
            Ort::Value::CreateTensor(mem, positions, batch, tokens, 1)
        };
        const char *output = model->output.c_str();
        auto result = Ort::Value::CreateTensor(mem, probabilities, batch * labelCount, readings, 2);
        model->graph.Run(Ort::RunOptions{}, ports, inputs, std::size(ports), &output, &result, 1);
        return 1;
    } catch (...) { return 0; }
}
