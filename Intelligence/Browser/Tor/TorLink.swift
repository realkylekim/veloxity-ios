import Combine
import Foundation
import UIKit

/// Tor, running inside the app. Whatever asks to go through it gets a proxy that has no way round: when Tor is not
/// connected, nothing is loaded.
@MainActor final class TorLink:ObservableObject {
    static let shared = TorLink()
    enum Phase:Equatable { case off, connecting(Int), ready, failed }
    @Published private(set) var phase = Phase.off { didSet { NetGate.shared.tor(at:phase == .ready ? port : nil) } }
    private var port:UInt16 = 0 { didSet { NetGate.shared.tor(at:phase == .ready ? port : nil) } }
    private var line:TorLine?
    private var joining:Task<Void,Error>?
    static var present:Bool { VXTorPresent() }
    static var version:String { String(cString:VXTorVersion()) }

    private init() {
        // iOS closes sockets while the app sleeps. Tor is told to look at its connections again.
        NotificationCenter.default.addObserver(forName:UIApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.wake() } }
    }

    /// Returns when pages can be loaded through Tor.
    func connect(_ progress:@escaping (Int)->Void = { _ in }) async throws {
        if phase == .ready, VXTorRunning() { return }
        guard Self.present else { throw AgentProblem("This copy of the app has no Tor. Choose another search engine in Settings.") }
        let work = joining ?? Task { try await self.join() }
        joining = work
        let watch = $phase.sink { if case .connecting(let part) = $0 { progress(part) } }
        defer { watch.cancel() }
        do { try await work.value; joining = nil } catch { joining = nil; throw error }
    }
    private func join() async throws {
        phase = .connecting(0)
        do {
            if line == nil {
                let home = URL.applicationSupportDirectory.appending(path:"Tor")
                try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication,.posixPermissions:0o700])
                var place = home; var keep = URLResourceValues(); keep.isExcludedFromBackup = true
                try? place.setResourceValues(keep)
                let words = ["tor","--ignore-missing-torrc","--DataDirectory",home.path,"--SocksPort","auto IsolateSOCKSAuth","--ClientOnly","1","--AvoidDiskWrites","1","--DormantCanceledByStartup","1","--Log","err file /dev/null"]
                let control = words.withStrings { VXTorStart(Int32(words.count),$0) }
                guard control >= 0 else { throw AgentProblem("Tor could not start. Close the app and open it again.") }
                line = TorLine(control)
            }
            guard let line else { return }
            let set = TorSettings.load(), word = TorSettings.word
            _ = await line.ask("SETCONF DisableNetwork=1")
            let doors = try await BridgeDoors.shared.open(set.chosen,proxy:set.proxy.address(word))
            guard set.bridges == .none || !set.chosen.isEmpty else { throw AgentProblem("There is no usable bridge. The person can change this in Settings, Network.") }
            for order in set.orders(doors:doors,word:word) {
                guard await line.ask(order).hasPrefix("250") else { throw AgentProblem("Tor did not accept the bridge or the proxy. The person can change them in Settings, Network.") }
            }
            _ = await line.ask("SETCONF DisableNetwork=0")
            _ = await line.ask("SIGNAL ACTIVE")
            let end = ContinuousClock.now + .seconds(set.bridges == .none ? 120 : 240)
            while true {
                guard VXTorRunning() else { throw AgentProblem("Tor stopped. Close the app and open it again.") }
                guard .now < end else { throw AgentProblem("Tor could not connect. This network may block it.") }
                let part = TorLine.progress(await line.ask("GETINFO status/bootstrap-phase")) ?? 0
                if part >= 100 { break }
                if phase != .connecting(part) { phase = .connecting(part) }
                try await Task.sleep(for:.milliseconds(250))
            }
            guard let found = TorLine.port(await line.ask("GETINFO net/listeners/socks")) else { throw AgentProblem("Tor gave no way in.") }
            port = found
            phase = .ready
        } catch { phase = .failed; throw error }
    }
    private func wake() {
        guard phase == .ready, let line else { return }
        Task {
            _ = await line.ask("SIGNAL ACTIVE")
            if let now = TorLine.port(await line.ask("GETINFO net/listeners/socks")) { port = now } else { phase = .off }
        }
    }
    /// Bridges or proxy changed. What is connected leaves the old way and takes the new one.
    func renew() {
        guard line != nil, phase != .off else { return }
        joining?.cancel(); joining = nil
        phase = .off
        Task { if BrowserSettings.load().throughTor { try? await connect() } else { rest() } }
    }
    /// Stops all of Tor's traffic when nobody uses it.
    func rest() {
        guard let line, phase != .off, joining == nil else { return }
        phase = .off
        Task { _ = await line.ask("SETCONF DisableNetwork=1"); await BridgeDoors.shared.close() }
    }

    /// A session through Tor. The name keeps its traffic on a path of its own.
    func session(for name:String) async throws -> URLSession {
        try await connect()
        guard await NetGate.shared.open() else { throw URLError(.cannotConnectToHost) }
        let set = URLSessionConfiguration.ephemeral
        set.proxyConfigurations = NetGate.shared.proxies(for:name,tor:true)
        set.timeoutIntervalForRequest = 40
        set.httpAdditionalHeaders = ["User-Agent":"Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"]
        return .guarded(set)
    }
}

/// The control connection. One question at a time.
actor TorLine {
    private let file:Int32
    private var rest = Data()
    init(_ file:Int32) { self.file = file; var wait = timeval(tv_sec:5,tv_usec:0); setsockopt(file,SOL_SOCKET,SO_RCVTIMEO,&wait,socklen_t(MemoryLayout<timeval>.size)) }
    func ask(_ words:String) -> String {
        let data = Array((words + "\r\n").utf8)
        guard write(file,data,data.count) == data.count else { return "" }
        var answer = ""
        while let line = next() {
            answer += line + "\n"
            // The last line has a space after its number.
            if line.count > 3, line.prefix(3).allSatisfy(\.isNumber), line.dropFirst(3).first == " " { break }
        }
        return answer
    }
    private func next() -> String? {
        while true {
            if let end = rest.firstRange(of:Data("\r\n".utf8)) {
                let line = String(decoding:rest[rest.startIndex..<end.lowerBound],as:UTF8.self)
                rest = Data(rest[end.upperBound...])
                return line
            }
            var piece = [UInt8](repeating:0,count:4096)
            let got = read(file,&piece,piece.count)
            guard got > 0 else { return nil }
            rest.append(contentsOf:piece.prefix(got))
        }
    }
    nonisolated static func progress(_ text:String) -> Int? { text.firstMatch(of:/PROGRESS=(\d+)/).flatMap { Int($0.1) } }
    nonisolated static func port(_ text:String) -> UInt16? { text.firstMatch(of:/127\.0\.0\.1:(\d+)/).flatMap { UInt16($0.1) } }
}
private extension [String] {
    func withStrings<R>(_ body:([UnsafePointer<CChar>?])->R) -> R {
        let copies = map { strdup($0) }
        defer { copies.forEach { free($0) } }
        return body(copies.map { UnsafePointer($0) })
    }
}
