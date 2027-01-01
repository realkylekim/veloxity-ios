import Metal

/// Refits directly from the deformed skin. Hair uses its opacity-aware shadow map.
@MainActor final class CompanionRayMesh {
    private let descriptor: MTLPrimitiveAccelerationStructureDescriptor
    private let acceleration: MTLAccelerationStructure
    private let scratch: MTLBuffer
    private var queue: MTLCommandQueue?

    init?(device: MTLDevice, asset: YunaAsset) {
        guard device.supportsRaytracing else { return nil }
        let storage: MTLResourceOptions = [.storageModePrivate, .hazardTrackingModeTracked]
        let geometries = asset.draws.filter { $0.part.rayOpaque && !$0.isVeil }.map { draw in
            let part = draw.part
            let mesh = MTLAccelerationStructureTriangleGeometryDescriptor()
            mesh.vertexBuffer = asset.points
            mesh.vertexFormat = .float3
            mesh.vertexStride = 36
            mesh.indexBuffer = asset.indices
            mesh.indexBufferOffset = part.offset * 4
            mesh.indexType = .uint32
            mesh.triangleCount = part.count / 3
            mesh.opaque = true
            return mesh
        }
        guard !geometries.isEmpty else { return nil }
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.usage = .refit
        descriptor.geometryDescriptors = geometries
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        let bytes = max(256, sizes.buildScratchBufferSize, sizes.refitScratchBufferSize)
        guard sizes.accelerationStructureSize > 0, bytes <= device.maxBufferLength,
              let acceleration = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: bytes, options: storage) else { return nil }
        acceleration.label = "Companion character BLAS"
        scratch.label = "Companion character build and refit scratch"
        self.descriptor = descriptor
        self.acceleration = acceleration
        self.scratch = scratch
    }

    /// Commit frames in encoding order on the stage queue. Direct bindings of
    /// tracked, device-allocated resources order compute → refit → fragment reads,
    /// including reads from the previous frame before the next in-place update.
    func encode(command: MTLCommandBuffer) -> MTLAccelerationStructure? {
        guard queue == nil || queue === command.commandQueue else { return nil }
        guard let encoder = command.makeAccelerationStructureCommandEncoder() else { return nil }
        if queue == nil {
            encoder.label = "Build character BLAS"
            encoder.build(accelerationStructure: acceleration, descriptor: descriptor,
                          scratchBuffer: scratch, scratchBufferOffset: 0)
        } else {
            encoder.label = "Refit character BLAS"
            encoder.refit(sourceAccelerationStructure: acceleration, descriptor: descriptor,
                          destinationAccelerationStructure: acceleration, scratchBuffer: scratch, scratchBufferOffset: 0,
                          options: .vertexData)
        }
        encoder.endEncoding()
        return acceleration
    }

    /// Only a committed build can feed a later refit. A dropped drawable
    /// or unavailable frame slot may discard every encoder in a command.
    func didSubmit(on commandQueue: MTLCommandQueue) {
        if queue == nil { queue = commandQueue }
    }
}
