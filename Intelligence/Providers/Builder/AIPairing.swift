import Foundation
import CryptoKit

enum AIServe {
    static let service = "_veloxity-ai._tcp"
    struct Device:Sendable {
        fileprivate let key:Curve25519.Signing.PrivateKey
        init() { key = .init() }
        init(privateKey:Data) throws { key = try .init(rawRepresentation:privateKey) }
        var publicKey:Data { key.publicKey.rawRepresentation }
        var privateKey:Data { key.rawRepresentation }
    }
    static func code() -> String { String(format:"%06d",Int.random(in:0..<1_000_000)) }
}

// Serialize access on the owning connection. A session must never be copied or rewound.
final class AIPairing {
    enum Role { case client, server }
    enum State { case idle, hello, challenge, proof, connected, locked }
    private(set) var state = State.idle
    private(set) var attemptsRemaining = 3
    private(set) var peer:Data?
    private let role:Role, device:AIServe.Device, pinned:Data?
    private var code:Data?, ephemeral:Curve25519.KeyAgreement.PrivateKey?
    private var transcript = Data(), candidate = Data()
    private var root:SymmetricKey?, tx:SymmetricKey?, rx:SymmetricKey?
    private var sent:UInt64 = 0, received:UInt64 = 0
    private let denied = AIFault(.credentials,"Pairing confirmation failed.")
    private let invalid = AIFault(.rejected,"Unexpected pairing frame.")
    private var tag:Data { Data([86,65,73,1,pinned == nil ? 0 : 1]) }
    init(_ role:Role,device:AIServe.Device,code:String) throws {
        guard code.utf8.count == 6,code.utf8.allSatisfy({ (48...57).contains($0) }) else { throw AIBuilderHTTP.invalid }
        self.role = role; self.device = device; self.code = Data(code.utf8); pinned = nil
    }
    init(_ role:Role,device:AIServe.Device,reconnect peer:Data) throws {
        guard peer.count == 32,peer != device.publicKey else { throw AIBuilderHTTP.invalid }
        self.role = role; self.device = device; pinned = peer
    }
    private func hello(_ type:UInt8) -> Data {
        let key = Curve25519.KeyAgreement.PrivateKey()
        ephemeral = key
        return tag + Data([type]) + key.publicKey.rawRepresentation + device.publicKey
    }
    func start() throws -> Data {
        guard role == .client,state == .idle else { throw invalid }
        state = .hello; transcript = hello(1)
        return transcript
    }
    private func derive(_ frame:Data) throws {
        guard let ephemeral else { throw invalid }
        candidate = Data(frame.suffix(32))
        guard candidate != device.publicKey,pinned == nil || pinned == candidate else { throw denied }
        let remote = try Curve25519.KeyAgreement.PublicKey(rawRepresentation:frame.dropFirst(6).prefix(32))
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with:remote)
        root = secret.hkdfDerivedSymmetricKey(using:SHA256.self,salt:Data(SHA256.hash(data:transcript)),
                                              sharedInfo:Data("Veloxity AI pairing v1".utf8)+(code ?? Data()),outputByteCount:32)
        self.ephemeral = nil
    }
    private func key(_ label:String) throws -> SymmetricKey {
        guard let root else { throw invalid }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial:root,info:Data(label.utf8),outputByteCount:32)
    }
    private func proof(_ type:UInt8) throws -> Data {
        let bytes = tag + Data([type])
        let signature = try device.key.signature(for:transcript+bytes)
        let mac = HMAC<SHA256>.authenticationCode(for:transcript+bytes+signature,using:try key("confirm-\(type)"))
        return bytes + signature + Data(mac)
    }
    private func verify(_ frame:Data,_ type:UInt8) throws {
        let data = Data(frame.prefix(70))
        guard frame.count == 102,frame.starts(with:tag+Data([type])),
              HMAC<SHA256>.isValidAuthenticationCode(frame.suffix(32),authenticating:transcript+data,using:try key("confirm-\(type)")),
              try Curve25519.Signing.PublicKey(rawRepresentation:candidate).isValidSignature(data.suffix(64),for:transcript+data.prefix(6)) else { throw denied }
    }
    private func connect() throws {
        tx = try key(role == .client ? "client" : "server")
        rx = try key(role == .client ? "server" : "client")
        peer = candidate; root = nil; code = nil; state = .connected
    }
    func receive(_ frame:Data) throws -> Data? {
        guard state != .locked,state != .connected else { throw invalid }
        do {
            switch (role,state) {
            case (.server,.idle):
                guard frame.count == 70,frame.starts(with:tag+Data([1])) else { throw invalid }
                let answer = hello(2)
                transcript = frame+answer
                try derive(frame); state = .challenge
                return answer
            case (.client,.hello):
                guard frame.count == 70,frame.starts(with:tag+Data([2])) else { throw invalid }
                transcript += frame
                try derive(frame); state = .proof
                return try proof(3)
            case (.server,.challenge):
                try verify(frame,3)
                let answer = try proof(4)
                try connect()
                return answer
            case (.client,.proof):
                try verify(frame,4); try connect()
                return nil
            default: throw invalid
            }
        } catch {
            attemptsRemaining -= 1; ephemeral = nil; root = nil; candidate = Data(); transcript = Data()
            state = attemptsRemaining == 0 ? .locked : .idle
            if state == .locked { code = nil }
            throw denied
        }
    }
    private func counter(_ value:UInt64) -> Data { withUnsafeBytes(of:value.bigEndian) { Data($0) } }
    func seal(_ message:Data) throws -> Data {
        guard let tx,state == .connected,sent < .max,message.count <= 8 << 20 else { throw invalid }
        let header = tag+Data([5])+counter(sent)
        let nonce = try ChaChaPoly.Nonce(data:Data(repeating:0,count:4)+counter(sent))
        let box = try ChaChaPoly.seal(message,using:tx,nonce:nonce,authenticating:header)
        sent += 1
        return header+box.ciphertext+box.tag
    }
    func open(_ frame:Data) throws -> Data {
        let header = tag+Data([5])+counter(received)
        guard let rx,state == .connected,received < .max,frame.starts(with:header),
              frame.count >= 30,frame.count <= (8 << 20)+30 else { throw invalid }
        let nonce = try ChaChaPoly.Nonce(data:Data(repeating:0,count:4)+counter(received))
        guard let box = try? ChaChaPoly.SealedBox(nonce:nonce,ciphertext:frame.dropFirst(14).dropLast(16),tag:frame.suffix(16)),
              let message = try? ChaChaPoly.open(box,using:rx,authenticating:header) else { throw invalid }
        received += 1
        return message
    }
}
