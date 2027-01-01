#if DEBUG
@preconcurrency import Metal
import UIKit
import OSLog
import simd

/// Identical kinematic input for the rigid reference and the physical render.
/// Only primary bones are addressed. Hair, ear, cloth, and tissue offsets come
/// exclusively from the GPU solver. No UI or audio is recorded.
@MainActor final class CompanionMotionProof {
    private let count = 144
    private var pose: [simd_float4x4]?
    let directory: URL
    init?(look: String) {
        guard ProcessInfo.processInfo.arguments.contains("-companion-motion-proof") else { return nil }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Motion-" + look)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return nil }
    }

    func configure(_ options: inout CompanionOptions, index: Int) {
        options = .preset(.ultra)
        if index < count {
            options.softBody = 0
            options.hairPhysics = 0
            options.cloth = 0
        }
    }

    func keyPose(_ asset: YunaAsset, neutral: [simd_float4x4], index: Int) -> [simd_float4x4] {
        if pose == nil { pose = neutral }
        let t = Float(min(count - 1, index < count ? index : index - count))
        // Tilt, turn and brake, reverse, lean and recover. Degrees per joint.
        let keys: [(Float, SIMD3<Float>)] = [
            (0, .zero), (10, .zero), (38, [0, -18, 0]), (45, [43, -3, 4]),
            (65, [43, -3, 4]), (77, [-32, 8, -6]), (85, [17, 1, 0]),
            (94, [-17, 2, 3]), (105, [0, 0, 0]), (117, [0, 3, -12]),
            (126, .zero), (144, .zero)
        ]
        let k = keys.firstIndex { $0.0 > t } ?? keys.count-1
        let (start, a) = keys[k-1], (end, b) = keys[k]
        let u = (t - start) / (end - start)
        let degrees = (a + (b - a) * (u*u*(3-2*u))) * (Float.pi / 180)
        var bones = pose ?? neutral
        func rotate(_ joint: Int, _ q: simd_quatf) {
            let origin = bones[joint] * SIMD4<Float>(asset.rig.rest[joint], 1)
            var delta = simd_float4x4(q)
            delta.columns.3 += origin - delta * origin
            var affected = [Bool](repeating: false, count: bones.count)
            for i in joint..<bones.count {
                let parent = asset.rig.parents[i]
                affected[i] = joint == i || (parent >= 0 && affected[parent])
                if affected[i] { bones[i] = delta * bones[i] }
            }
        }
        if let spine = asset.rig.names.firstIndex(of: "CC_Base_Spine02") {
            rotate(spine, simd_quatf(angle: degrees.z, axis: [1,0,0]))
        }
        rotate(asset.headJoint, simd_quatf(angle: degrees.x, axis: [0,1,0]) *
               simd_quatf(angle: degrees.y, axis: [0,0,1]))
        return bones
    }

    func write(_ frame: MTLTexture, on command: MTLCommandBuffer, index: Int) {
        guard index < 2 * count else { return }
        CompanionFrameProof.capture(frame, on: command, url: directory.appendingPathComponent(String(format: "%03d.jpg",index)))
    }
}

/// Native readback from the same drawable presented by MTKView.

enum CompanionFrameProof {
    static func beginFrameCapture(_ queue: MTLCommandQueue) -> Bool {
        let manager = MTLCaptureManager.shared()
        let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "xythera.chat", category: "CompanionDiagnostics")
        guard manager.supportsDestination(.gpuTraceDocument), !manager.isCapturing else {
            log.notice("Frame capture unavailable on this device or already in use")
            return false
        }
        let descriptor = MTLCaptureDescriptor()
        descriptor.captureObject = queue
        descriptor.destination = .gpuTraceDocument
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Companion-\(UUID()).gputrace")
        descriptor.outputURL = url
        do {
            try manager.startCapture(with: descriptor)
            log.notice("Capturing stage frame to \(url.path, privacy: .public)")
            return true
        } catch {
            log.error("Frame capture unavailable: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    static func capture(_ frame: MTLTexture, on command: MTLCommandBuffer, url: URL) {
        let w = frame.width, h = frame.height
        let row = (4 * w + 255) & ~255
        guard frame.pixelFormat == .bgra8Unorm,
              let bytes = command.device.makeBuffer(length: row * h, options: .storageModeShared),
              let blit = command.makeBlitCommandEncoder() else { return }
        blit.label = "Companion diagnostic frame"
        blit.copy(from: frame, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                  sourceSize: .init(width: w, height: h, depth: 1), to: bytes,
                  destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * h)
        blit.endEncoding()
        command.addCompletedHandler { result in
            guard result.status == .completed else { return }
            let data = Data(bytes: bytes.contents(), count: row * h)
            DispatchQueue.global(qos: .utility).async {
                let info = CGBitmapInfo.byteOrder32Little.union(.init(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
                guard let source = CGDataProvider(data: data as CFData),
                      let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                      let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: row, space: rgb, bitmapInfo: info, provider: source,
                                      decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
                let image = UIImage(cgImage: cg)
                let encoded = url.pathExtension == "jpg" ? image.jpegData(compressionQuality: 0.95) : image.pngData()
                try? encoded?.write(to: url, options: .atomic)
            }
        }
    }
}
#endif
