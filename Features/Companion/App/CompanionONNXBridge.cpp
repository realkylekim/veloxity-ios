#include "CompanionONNXBridge.h"
#if __has_include(<onnxruntime/onnxruntime_cxx_api.h>)
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

namespace {
using Kind = ONNXTensorElementDataType;
using Symbols = std::unordered_map<std::string, int64_t>;
constexpr size_t maxRank = 12;
constexpr size_t maxElements = 16 * 1024 * 1024;
thread_local char diagnostic[512];

template<typename F>
bool checked(F operation) noexcept {
    try { operation(); return true; }
    catch (const std::exception &error) {
        std::snprintf(diagnostic, sizeof diagnostic, "%s", error.what());
    }
    catch (...) { std::snprintf(diagnostic, sizeof diagnostic, "ONNX inference error"); }
    return false;
}

void require(bool valid, const char *message) {
    if (!valid) throw std::invalid_argument(message);
}

struct Port {
    std::string name;
    Kind kind;
    std::vector<int64_t> shape;
    std::vector<std::string> symbols;

    Port(Ort::Session &session, bool output, size_t i) {
        Ort::AllocatorWithDefaultOptions allocator;
        auto key = output ? session.GetOutputNameAllocated(i, allocator)
                          : session.GetInputNameAllocated(i, allocator);
        require(key && *key, "Empty ONNX port name");
        name = key.get();
        auto info = output ? session.GetOutputTypeInfo(i) : session.GetInputTypeInfo(i);
        require(info.GetONNXType() == ONNX_TYPE_TENSOR, "Expected a dense tensor");
        const auto descriptor = info.GetTensorTypeAndShapeInfo();
        kind = descriptor.GetElementType();
        require(kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT16
                || kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32 || kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64
                || kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL, "Unsupported motion tensor type");
        shape = descriptor.GetShape();
        require(shape.size() <= maxRank, "Motion tensor rank out of bounds");
        for (auto label : descriptor.GetSymbolicDimensions()) symbols.emplace_back(label ? label : "");
        require(symbols.size() == shape.size(), "Inconsistent ONNX dimensions");
    }

    void validate(const int64_t *dims, size_t rank, size_t count, Symbols &bound) const {
        require(rank == shape.size() && (!rank || dims), "Motion tensor rank mismatch");
        size_t product = 1;
        for (size_t i = 0; i < rank; ++i) {
            require(dims[i] > 0 && (shape[i] < 0 || dims[i] == shape[i]), "Motion tensor dimension mismatch");
            require(static_cast<size_t>(dims[i]) <= maxElements / product, "Motion tensor too large");
            product *= static_cast<size_t>(dims[i]);
            if (!symbols[i].empty()) {
                auto entry = bound.emplace(symbols[i], dims[i]);
                require(entry.first->second == dims[i], "Inconsistent symbolic dimension");
            }
        }
        require(product == count, "Motion tensor value count mismatch");
    }
};

struct Output {
    std::vector<int64_t> shape;
    std::vector<float> floats;
    std::vector<int64_t> integers;
};

template<typename T>
void copyIntegers(const Ort::Value &tensor, Output &out, size_t count) {
    auto values = tensor.GetTensorData<T>();
    out.integers.assign(values, values + count);
}

Ort::SessionOptions options() {
    Ort::SessionOptions opts;
    opts.SetIntraOpNumThreads(2);
    opts.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
    opts.AddConfigEntry("session.intra_op.allow_spinning", "0");
    // SOMA's CPU execution promotes half weights through many temporary
    // casts. Caching the first run's allocation pattern retains another
    // large slab alongside those temporaries from the second run onward.
    opts.DisableCpuMemArena();
    opts.DisableMemPattern();
    return opts;
}
} // namespace

struct VXMotionGraph {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "CompanionMotion"};
    Ort::Session session;
    std::vector<Port> inputs, outputs;
    std::vector<const char *> inNames, outNames;
    explicit VXMotionGraph(const char *path) : session(env, path, options()) {
        auto n = session.GetInputCount(), m = session.GetOutputCount();
        require(n && n <= 128 && m && m <= 128, "Invalid motion graph port count");
        for (size_t i = 0; i < n; ++i) inputs.emplace_back(session, false, i);
        for (size_t i = 0; i < m; ++i) outputs.emplace_back(session, true, i);
        for (auto &port : inputs) inNames.push_back(port.name.c_str());
        for (auto &port : outputs) outNames.push_back(port.name.c_str());
    }
};

struct VXMotionRun {
    VXMotionGraph &graph;
    Ort::RunOptions options;
    std::atomic<bool> cancelled{false};
    std::vector<Ort::Value> feeds;
    std::vector<Output> results;
    Symbols symbols;
    size_t remaining = maxElements;

    explicit VXMotionRun(VXMotionGraph &graph) : graph(graph) {}

    void feed(const int64_t *shape, size_t rank, const float *f, const int64_t *ints, size_t count) {
        require(!cancelled && feeds.size() < graph.inputs.size() && count <= remaining, "Invalid feed");
        const auto &port = graph.inputs[feeds.size()];
        port.validate(shape, rank, count, symbols);
        const bool half = port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT16;
        const bool real = half || port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT;
        require(real ? f && !ints : ints && !f, "Incorrect input data type");
        Ort::AllocatorWithDefaultOptions allocator;
        auto value = Ort::Value::CreateTensor(allocator, shape, rank, port.kind);
        if (real) {
            for (size_t i = 0; i < count; ++i) {
                require(std::isfinite(f[i]) && (!half || std::abs(f[i]) <= 65504.f), "Invalid floating input");
            }
            if (half) {
                auto data = value.GetTensorMutableData<Ort::Float16_t>();
                for (size_t i = 0; i < count; ++i) data[i] = Ort::Float16_t(f[i]);
            } else {
                std::copy_n(f, count, value.GetTensorMutableData<float>());
            }
        } else if (port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64) {
            std::copy_n(ints, count, value.GetTensorMutableData<int64_t>());
        } else if (port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32) {
            auto data = value.GetTensorMutableData<int32_t>();
            for (size_t i = 0; i < count; ++i) {
                require(ints[i] >= INT32_MIN && ints[i] <= INT32_MAX, "Integer out of range");
                data[i] = static_cast<int32_t>(ints[i]);
            }
        } else {
            auto data = value.GetTensorMutableData<bool>();
            for (size_t i = 0; i < count; ++i) {
                require(ints[i] == 0 || ints[i] == 1, "Expected a Boolean mask");
                data[i] = ints[i] != 0;
            }
        }
        remaining -= count;
        feeds.push_back(std::move(value));
    }

    void invoke() {
        require(!cancelled && feeds.size() == graph.inputs.size() && results.empty(), "Incomplete motion input");
        auto tensors = graph.session.Run(options, graph.inNames.data(), feeds.data(), feeds.size(),
                                         graph.outNames.data(), graph.outNames.size());
        require(!cancelled && tensors.size() == graph.outputs.size(), "Missing motion output");
        for (size_t i = 0; i < tensors.size(); ++i) {
            const auto &tensor = tensors[i];
            const auto &port = graph.outputs[i];
            require(tensor.IsTensor(), "Expected a tensor");
            const auto desc = tensor.GetTensorTypeAndShapeInfo();
            const auto count = desc.GetElementCount();
            require(count <= remaining && desc.GetElementType() == port.kind, "Malformed motion output");
            remaining -= count;
            Output out;
            out.shape = desc.GetShape();
            port.validate(out.shape.data(), out.shape.size(), count, symbols);
            if (port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64) copyIntegers<int64_t>(tensor, out, count);
            else if (port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32) copyIntegers<int32_t>(tensor, out, count);
            else if (port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL) copyIntegers<bool>(tensor, out, count);
            else {
                out.floats.resize(count);
                if (port.kind == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT16) {
                    auto data = tensor.GetTensorData<Ort::Float16_t>();
                    for (size_t j = 0; j < count; ++j) out.floats[j] = data[j].ToFloat();
                } else {
                    std::copy_n(tensor.GetTensorData<float>(), count, out.floats.begin());
                }
                for (auto v : out.floats) require(std::isfinite(v), "Non-finite motion output");
            }
            results.push_back(std::move(out));
        }
    }
};

VXMotionGraph *VXMotionOpen(const char *path) {
    VXMotionGraph *graph = nullptr;
    checked([&] { require(path && *path, "Missing ONNX path"); graph = new VXMotionGraph(path); });
    return graph;
}
void VXMotionClose(VXMotionGraph *graph) { delete graph; }
size_t VXMotionCount(const VXMotionGraph *graph, bool outputs) {
    return outputs ? graph->outputs.size() : graph->inputs.size();
}
VXMotionPort VXMotionDescribe(const VXMotionGraph *graph, bool outputs, size_t index) {
    const auto &ports = outputs ? graph->outputs : graph->inputs;
    if (index >= ports.size()) return {};
    const auto &port = ports[index];
    return {port.name.c_str(), int32_t(port.kind), port.shape.data(), port.shape.size()};
}
VXMotionRun *VXMotionBegin(VXMotionGraph *graph) {
    VXMotionRun *run = nullptr;
    checked([&] { run = new VXMotionRun(*graph); });
    return run;
}
void VXMotionEnd(VXMotionRun *run) { delete run; }
bool VXMotionFeed(VXMotionRun *run, const int64_t *shape, size_t rank,
                  const float *floats, const int64_t *integers, size_t count) {
    return checked([&] { run->feed(shape, rank, floats, integers, count); });
}
bool VXMotionInvoke(VXMotionRun *run) { return checked([&] { run->invoke(); }); }
VXMotionOutput VXMotionRead(const VXMotionRun *run, size_t i) {
    if (i >= run->results.size()) return {};
    const auto &out = run->results[i];
    return {out.shape.data(), out.shape.size(), out.floats.empty() ? nullptr : out.floats.data(),
            out.integers.empty() ? nullptr : out.integers.data(), out.floats.size() + out.integers.size()};
}
void VXMotionCancel(VXMotionRun *run) {
    run->cancelled = true;
    checked([&] { run->options.SetTerminate(); });
}
const char *VXMotionLastError() { return diagnostic; }
#endif
