import CryptoKit
import Foundation
import Security
import llama
import os

/// One text-only, single-sequence prefill on LocalEngine's actor. The caller
/// supplies a conversation ID only for an opted-in, non-private conversation.
/// No prompts, tokens, conversation IDs, or plaintext KV files are persisted.
final class PrefixCache {
    private static let mib = 1 << 20
    private static let entryLimit = 32 * mib
    private static let directory = URL.cachesDirectory.appending(path: "LocalPrefix", directoryHint: .isDirectory)
    // A purge or budget change also invalidates writers still doing prefill.
    private static let generation = OSAllocatedUnfairLock(initialState: UInt64(0))
    private struct Candidate {
        let count: Int
        let name: String
        var file: URL { PrefixCache.directory.appending(path: name) }
        var aad: Data { Data(name.utf8) }
    }

    private let key: SymmetricKey
    private let epoch: UInt64
    private let budget: Int
    private let candidates: [Candidate]
    let checkpoint: Int
    private(set) var readBytes: Int64 = 0
    private(set) var writtenBytes: Int64 = 0

    init?(scope: String?, modelDigest: String, tuning: RuntimeTuning, shape: RuntimeTuning.CacheShape?,
          tokens: [Int32], budgetBytes: Int, precision: String = "default") {
        guard let scope, !scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              modelDigest.utf8.count == 64, modelDigest.utf8.allSatisfy({ $0.isHexDigitASCII }),
              let shape, !Task.isCancelled, tokens.count <= tuning.context, tokens.count > 128,
              budgetBytes > Self.mib, let engine = llama_version() else { return nil }
        // Keep a suffix for fresh logits. Powers of two bound full-state writes
        // as the conversation grows. Leave room for KV headers and positions.
        let perToken = shape.bytesPerToken(quantized: tuning.quantizeKeys)
        guard perToken > 0 else { return nil }
        let limit = min(tokens.count - 1, (min(Self.entryLimit, budgetBytes) - 65536) / perToken)
        guard limit >= 128, Self.headroom(128 * perToken),
              let session = Self.generation.withLock({ epoch -> (UInt64, SymmetricKey)? in
                  guard ExtendedMemorySettings.current.prefixLimit >= budgetBytes,
                        let root = Self.secret(create: true) else { return nil }
                  return (epoch, root)
              }) else { return nil }

        let namespace = Self.tag(Data(scope.utf8), key: session.1)
        let identity = [
            "prefix-v2", namespace, modelDigest, String(cString: engine), String(LLAMA_STATE_SEQ_VERSION),
            Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            String(tuning.context), String(tuning.batch), String(tuning.threads), String(tuning.gpuLayers),
            String(tuning.quantizeKeys), precision, String(shape.layers), String(shape.keysPerToken), String(shape.valuesPerToken)
        ].joined(separator: "\u{0}")
        let secret = HKDF<SHA256>.deriveKey(inputKeyMaterial: session.1, info: Data(identity.utf8), outputByteCount: 32)
        let lookup = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, info: Data("lookup".utf8), outputByteCount: 32)
        var entries: [Candidate] = []
        var length = 128
        while length <= limit {
            let digest = tokens.prefix(length).withUnsafeBytes { Self.tag($0, key: lookup) }
            entries.append(Candidate(count: length, name: namespace + "-" + digest))
            length *= 2
        }
        key = secret
        epoch = session.0
        budget = budgetBytes
        candidates = entries
        checkpoint = length / 2
    }

    /// Recover only authenticated state on a fresh context. A failed or partial
    /// llama import may already have mutated memory. Clear it before cold decode.
    func restore(_ context: OpaquePointer) -> Int {
        guard let memory = llama_get_memory(context), llama_memory_seq_pos_max(memory, 0) == -1 else { return 0 }
        return Self.generation.withLockUnchecked { current in
            guard current == epoch, !Task.isCancelled,
                  let files = try? Self.prune(budget: budget) else { return 0 }
            for entry in candidates.reversed() {
                guard let size = files[entry.name] else { continue }
                guard Self.headroom(size), !Task.isCancelled else { return 0 }
                guard let handle = try? FileHandle(forReadingFrom: entry.file) else { continue }
                defer { try? handle.close() }
                guard let blob = try? handle.read(upToCount: size + 1) else { continue }
                readBytes += Int64(blob.count)
                guard blob.count == size, let box = try? AES.GCM.SealedBox(combined: blob),
                      var bytes = try? AES.GCM.open(box, using: key, authenticating: entry.aad) else {
                    try? FileManager.default.removeItem(at: entry.file)
                    continue
                }
                defer { bytes.resetBytes(in: 0..<bytes.count) }
                guard !Task.isCancelled else { return 0 }
                let consumed = bytes.withUnsafeBytes {
                    llama_state_seq_set_data(context, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, 0)
                }
                if consumed == bytes.count && consumed > 0,
                   llama_memory_seq_pos_min(memory, 0) == 0,
                   llama_memory_seq_pos_max(memory, 0) == entry.count - 1 {
                    return entry.count
                }
                llama_memory_clear(memory, true)
                try? FileManager.default.removeItem(at: entry.file)
                return 0
            }
            return 0
        }
    }

    /// Only at the checkpoint, before sampling. No logits or generated answer
    /// are written. Saving is opportunistic and must never fail a generation.
    @discardableResult func save(_ context: OpaquePointer) -> Bool {
        guard let entry = candidates.last, !Task.isCancelled,
              let memory = llama_get_memory(context),
              llama_memory_seq_pos_min(memory, 0) == 0,
              llama_memory_seq_pos_max(memory, 0) == checkpoint - 1,
              Self.generation.withLock({ $0 }) == epoch,
              !FileManager.default.fileExists(atPath: entry.file.path) else { return false }
        llama_synchronize(context)
        let size = llama_state_seq_get_size(context, 0)
        guard size > 0, size <= min(budget, Self.entryLimit) - 28,
              Self.headroom(size), !Task.isCancelled,
              let free = try? URL.cachesDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
              free > size + 256 * Self.mib else { return false }

        var bytes = Data(count: size)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let written = bytes.withUnsafeMutableBytes {
            llama_state_seq_get_data(context, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, 0)
        }
        guard written == size, !Task.isCancelled,
              let blob = try? AES.GCM.seal(bytes, using: key, authenticating: entry.aad).combined else { return false }
        return Self.generation.withLockUnchecked { current in
            guard current == epoch, !Task.isCancelled,
                  !FileManager.default.fileExists(atPath: entry.file.path) else { return false }
            do {
                var root = Self.directory
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                       attributes: [.protectionKey: FileProtectionType.complete])
                _ = try Self.prune(budget: budget, reserving: blob.count)
                var flags = URLResourceValues()
                flags.isExcludedFromBackup = true
                try root.setResourceValues(flags)
                try blob.write(to: entry.file, options: [.atomic, .completeFileProtection])
                writtenBytes += Int64(blob.count)
                return true
            } catch { return false }
        }
    }

    private static func headroom(_ size: Int) -> Bool {
        let live = MemoryGovernor.shared.snapshot()
        guard live.tier < .warning, !live.lowPowerMode else { return false }
        // Account for the plaintext, authenticated envelope and CryptoKit's
        // intermediate allocations. Skip cache I/O before risking generation.
        let required = UInt64(4 * size + 128 * mib)
        #if targetEnvironment(simulator)
        // Simulator reports 0 rather than an iOS Jetsam envelope.
        if live.availableHeadroomBytes == 0 {
            return live.effectiveProcessLimitBytes > live.physicalFootprintBytes + required
        }
        #endif
        return live.availableHeadroomBytes > required
    }

    // A replaced cache directory must never redirect cleanup into another store.
    private static func files(keys: Set<URLResourceKey> = []) throws -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        let meta = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard meta.isDirectory == true, meta.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
    }

    /// No manifest to corrupt or rewrite on every access. Discard interrupted
    /// atomic writes, expired entries and oldest excess files before admitting
    /// a new one. Reads never update recency or extend retention.
    private static func prune(budget: Int, reserving: Int = 0) throws -> [String:Int] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey]
        let files = try Self.files(keys: keys)
        let now = Date()
        var entries: [(URL, Int, Date)] = []
        for file in files {
            let name = file.lastPathComponent
            let meta = try file.resourceValues(forKeys: keys)
            guard meta.isRegularFile == true, meta.isSymbolicLink != true,
                  name.utf8.count == 129, name.split(separator: "-").map(\.count) == [64,64],
                  name.utf8.allSatisfy({ $0 == 45 || $0.isHexDigitASCII }),
                  let size = meta.fileSize, (29...entryLimit).contains(size),
                  let date = meta.contentModificationDate, (0...86400).contains(now.timeIntervalSince(date)) else {
                try fm.removeItem(at: file)
                continue
            }
            entries.append((file,size,date))
        }
        var remaining = budget - reserving
        var retained = [String:Int]()
        for (file,size,_) in entries.sorted(by: { $0.2 > $1.2 }) {
            if size <= remaining && retained.count < (reserving == 0 ? 16 : 15) {
                retained[file.lastPathComponent] = size
                remaining -= size
            } else {
                try fm.removeItem(at: file)
            }
        }
        return retained
    }

    static func trim(to budgetBytes: Int) {
        guard budgetBytes > 0 else { purge(); return }
        generation.withLock { epoch in
            epoch &+= 1
            _ = try? prune(budget: budgetBytes)
        }
    }

    static func purge(scope: String) { purge(scopes: [scope]) }

    static func purge(scopes: [String]) {
        guard !scopes.isEmpty else { return }
        generation.withLock { epoch in
            epoch &+= 1
            let fm = FileManager.default
            guard let files = try? Self.files(), !files.isEmpty else { return }
            guard let root = secret(create: false) else {
                try? fm.removeItem(at: directory)
                return
            }
            let prefixes = Set(scopes.map { tag(Data($0.utf8), key: root) })
            for file in files where prefixes.contains(String(file.lastPathComponent.prefix(64))) {
                try? fm.removeItem(at: file)
            }
        }
    }

    static func purge() {
        generation.withLock { epoch in
            epoch &+= 1
            try? FileManager.default.removeItem(at: directory)
            SecItemDelete(query as CFDictionary)
        }
    }

    private static func tag<D: DataProtocol>(_ value: D, key: SymmetricKey) -> String {
        HMAC<SHA256>.authenticationCode(for: value, using: key).map { String(format: "%02x", $0) }.joined()
    }

    private static var query: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Veloxity") + ".localprefix",
         kSecAttrAccount as String: "prefix-v1",
         kSecAttrSynchronizable as String: false]
    }

    private static func secret(create: Bool) -> SymmetricKey? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data: data) }
        guard create && status == errSecItemNotFound else { return nil }
        let key = SymmetricKey(size: .bits256)
        var record = query
        record[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { return nil }
        return key
    }
}

private extension UInt8 {
    var isHexDigitASCII: Bool { (48...57).contains(self) || (65...70).contains(self) || (97...102).contains(self) }
}
