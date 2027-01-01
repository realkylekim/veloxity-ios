import Foundation

/// One local ONNX graph per consumer. Call construction and run from a worker
/// actor. A second run waits for the previous one, while cancellation can
/// interrupt native inference without waiting for that lock.
final class CompanionONNX: @unchecked Sendable {
    enum Kind: Int32, Sendable {
        case float32 = 1, int32 = 6, int64 = 7, bool = 9, float16 = 10
    }
    struct Port: Sendable, Equatable {
        let shape: [Int]    // -1 is a dynamic axis
        let kind: Kind
    }
    struct Tensor: Sendable {
        let shape: [Int]
        let values: [Float]
        let integers: [Int64]

        init(_ values: [Float], shape: [Int]) {
            self.values = values
            self.shape = shape
            integers = []
        }

        /// Boolean tensors use 0 / 1, int32 values are range checked.
        init(integers: [Int64], shape: [Int]) {
            values = []
            self.shape = shape
            self.integers = integers
        }
    }
    enum Failure: Error {
        case unavailable, invalidPort, invalidInputs, inference(String)
    }

    let inputs: [String: Port]
    let outputs: [String: Port]

    #if COMPANION_STANDALONE && !COMPANION_ONNX
    init(url: URL) throws { throw Failure.unavailable }
    func run(_ input: [String: Tensor]) throws -> [String: Tensor] { throw Failure.unavailable }
    func cancel() {}
    #else
    private let graph: OpaquePointer
    private let inputOrder: [String]
    private let outputOrder: [String]
    private let serial = NSLock()
    private let activeLock = NSLock()
    private var active: OpaquePointer?

    init(url: URL) throws {
        guard url.isFileURL, !url.path.utf8.contains(0),
              FileManager.default.isReadableFile(atPath: url.path) else { throw Failure.unavailable }
        guard let session = url.withUnsafeFileSystemRepresentation({ VXMotionOpen($0) })
        else { throw Self.failure() }

        func describe(_ output: Bool) throws -> ([String: Port], [String]) {
            var ports: [String: Port] = [:], names: [String] = []
            for i in 0..<VXMotionCount(session, output) {
                let port = VXMotionDescribe(session, output, i)
                guard let raw = port.name, let name = String(validatingCString: raw),
                      ports[name] == nil, let kind = Kind(rawValue: port.kind)
                else { throw Failure.invalidPort }
                let shape = UnsafeBufferPointer(start: port.shape, count: port.rank).map(Int.init)
                ports[name] = Port(shape: shape, kind: kind)
                names.append(name)
            }
            return (ports, names)
        }
        do {
            (inputs, inputOrder) = try describe(false)
            (outputs, outputOrder) = try describe(true)
            graph = session
        } catch {
            VXMotionClose(session)
            throw error
        }
    }

    deinit { VXMotionClose(graph) }

    private static func failure() -> Failure {
        .inference(String(cString: VXMotionLastError()))
    }

    func cancel() {
        activeLock.lock()
        defer { activeLock.unlock() }
        if let active { VXMotionCancel(active) }
    }

    func run(_ input: [String: Tensor]) throws -> [String: Tensor] {
        guard input.count == inputs.count else { throw Failure.invalidInputs }
        serial.lock()
        defer { serial.unlock() }
        try Task.checkCancellation()
        guard let call = VXMotionBegin(graph) else { throw Self.failure() }
        activeLock.withLock { active = call }
        defer {
            activeLock.withLock { active = nil }
            VXMotionEnd(call)
        }

        for name in inputOrder {
            guard let tensor = input[name], tensor.shape.count == inputs[name]?.shape.count
            else { throw Failure.invalidInputs }
            let ok = tensor.shape.map(Int64.init).withUnsafeBufferPointer { dims in
                tensor.values.withUnsafeBufferPointer { f in
                    tensor.integers.withUnsafeBufferPointer { i in
                        VXMotionFeed(call, dims.baseAddress, dims.count, f.isEmpty ? nil : f.baseAddress,
                                     i.isEmpty ? nil : i.baseAddress, i.count + f.count)
                    }
                }
            }
            guard ok else { throw Self.failure() }
        }
        try Task.checkCancellation()
        guard VXMotionInvoke(call) else { throw Self.failure() }
        try Task.checkCancellation()
        var result = [String: Tensor]()
        for (i, key) in outputOrder.enumerated() {
            let out = VXMotionRead(call, i)
            let shape = UnsafeBufferPointer(start: out.shape, count: out.rank).map(Int.init)
            if let values = out.floats {
                result[key] = Tensor(Array(UnsafeBufferPointer(start: values, count: out.count)), shape: shape)
            } else if let integers = out.integers {
                result[key] = Tensor(integers: Array(UnsafeBufferPointer(start: integers, count: out.count)), shape: shape)
            } else {
                throw Failure.invalidPort
            }
        }
        return result
    }
    #endif
}
