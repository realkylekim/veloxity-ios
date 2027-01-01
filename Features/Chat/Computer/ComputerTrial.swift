#if DEBUG
import UIKit

/// For looking at the real thing without pressing through the app each time. Started with SIMCTL_CHILD_DOT_RUN="a command"
/// the Linux named in DOT_ON opens, never another one, and runs it in a terminal. Every line is one terminal. Not part of a release.
@MainActor enum ComputerTrial {
    static func start() {
        let given = ProcessInfo.processInfo.environment
        if given["DOT_GALLERY"] != nil { Task { try? await Task.sleep(for:.seconds(1.5)); KitGallery.show(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first) }; return }
        guard given["DOT_RUN"] != nil || given["DOT_SHOW"] != nil, let name = given["DOT_ON"], let book = ComputerBook.shared.all.first(where:{ $0.kind == .linux && $0.name == name }) else { return }
        Task {
            do {
                try await Task.sleep(for:.seconds(1.5))
                let session = try await ComputerAgent.shared.connect(book)
                if given["DOT_SCREEN"] != nil { _ = try await session.show() }
                for line in (given["DOT_RUN"] ?? "").split(separator:"\n") { _ = try await ShellTools.open(String(line),session,ComputerAgent.person) }
                if given["DOT_SHOW"] != nil { ComputerAgent.shared.takeOver(book.id) }
                if let port = given["DOT_PORT"].flatMap(Int.init) {
                    for _ in 0..<240 where !LocalServers.shared.servers(of:book.id).contains(where:{ $0.port == port && $0.state != .starting }) { try await Task.sleep(for:.milliseconds(250)) }
                    PreviewDesk.shared.open(URL(string:"http://localhost:\(port)\(given["DOT_PATH"] ?? "/")")!,on:book.id,person:given["DOT_SMALL"] == nil)
                }
                print("trial ready")
            } catch { print("trial failed",error) }
        }
    }
}
#endif
