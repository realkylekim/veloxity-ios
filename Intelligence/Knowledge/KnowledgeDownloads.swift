import Combine
import CryptoKit
import Foundation

/// Fetches libraries. A download goes on while the app is away, and goes on where it stopped after a break.
@MainActor final class KnowledgeDownloads:NSObject,ObservableObject {
    static let shared = KnowledgeDownloads()
    static let session = "xythera.chat.knowledge"
    struct Job:Codable,Identifiable,Equatable {
        enum State:String,Codable { case waiting, running, paused, checking, failed }
        var item:KnowledgeCatalog.Item
        var state = State.waiting
        var got:Int64 = 0
        var fault:String?
        var id:String { item.id }
        var share:Double { item.bytes > 0 ? min(1,Double(got) / Double(item.bytes)) : 0 }
    }
    @Published private(set) var jobs:[Job] = []
    /// Called by the app when iOS has delivered everything it held back.
    var delivered:(()->Void)?
    private var painted = Date.distantPast
    private static var ledger:URL { KnowledgeShelf.folder.appending(path:"downloads.json") }
    private static func rest(_ id:String) -> URL { KnowledgeShelf.folder.appending(path:id + ".resume") }
    private lazy var line:URLSession = {
        let set = URLSessionConfiguration.background(withIdentifier:Self.session)
        set.sessionSendsLaunchEvents = true
        set.isDiscretionary = false
        set.allowsExpensiveNetworkAccess = UserDefaults.standard.bool(forKey:"knowledge.cellular")
        set.allowsConstrainedNetworkAccess = false
        set.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration:set,delegate:self,delegateQueue:.main)
    }()

    private override init() {
        super.init()
        jobs = (try? Data(contentsOf:Self.ledger)).flatMap { try? JSONDecoder().decode([Job].self,from:$0) } ?? []
        guard !jobs.isEmpty else { return }
        line.getAllTasks { [weak self] tasks in
            let alive = Set(tasks.compactMap(\.taskDescription))
            Task { @MainActor in
                guard let self else { return }
                for at in self.jobs.indices where [.running,.waiting,.checking].contains(self.jobs[at].state) && !alive.contains(self.jobs[at].id) { self.jobs[at].state = .paused }
                self.keep()
            }
        }
    }
    static var free:Int64 { (try? URL.homeDirectory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0 }

    func start(_ item:KnowledgeCatalog.Item) {
        guard !jobs.contains(where:{ $0.id == item.id }), item.file != nil else { return }
        jobs.append(Job(item:item))
        go(item.id)
    }
    private func go(_ id:String) {
        guard let at = jobs.firstIndex(where:{ $0.id == id }), let url = jobs[at].item.file else { return }
        // Room for the file and for the phone to go on working.
        guard Self.free > jobs[at].item.bytes - jobs[at].got + (500 << 20) else { jobs[at].state = .failed; jobs[at].fault = BrowserAgent.say("There is not enough free space."); keep(); return }
        let task = (try? Data(contentsOf:Self.rest(id))).map { line.downloadTask(withResumeData:$0) } ?? line.downloadTask(with:url)
        try? FileManager.default.removeItem(at:Self.rest(id))
        task.taskDescription = id
        task.countOfBytesClientExpectsToReceive = jobs[at].item.bytes
        jobs[at].state = .running; jobs[at].fault = nil
        keep()
        task.resume()
    }
    func resume(_ id:String) { go(id) }
    func pause(_ id:String) {
        guard let at = jobs.firstIndex(where:{ $0.id == id }) else { return }
        jobs[at].state = .paused; keep()
        line.getAllTasks { tasks in
            for case let task as URLSessionDownloadTask in tasks where task.taskDescription == id { task.cancel { data in if let data { try? data.write(to:Self.rest(id)) } } }
        }
    }
    func cancel(_ id:String) {
        jobs.removeAll { $0.id == id }; keep()
        line.getAllTasks { tasks in tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() } }
        try? FileManager.default.removeItem(at:Self.rest(id))
    }
    private func keep() { try? JSONEncoder().encode(jobs).write(to:Self.ledger,options:.atomic) }
    private func fail(_ id:String,_ why:String) { if let at = jobs.firstIndex(where:{ $0.id == id }) { jobs[at].state = .failed; jobs[at].fault = why; keep() } }

    private func finish(_ id:String,_ file:URL) {
        guard let at = jobs.firstIndex(where:{ $0.id == id }), let url = jobs[at].item.file else { try? FileManager.default.removeItem(at:file); return }
        jobs[at].state = .checking; keep()
        Task {
            do {
                // The makers publish a fingerprint next to every file.
                if let (data,response) = try? await URLSession.guarded.data(from:url.appendingPathExtension("sha256")), (response as? HTTPURLResponse)?.statusCode == 200,
                   let want = String(decoding:data.prefix(200),as:UTF8.self).split(whereSeparator:\.isWhitespace).first, want.count == 64 {
                    guard try await Self.print(of:file) == want.lowercased() else { throw ZIMArchive.Fault(text:BrowserAgent.say("The file arrived damaged. Download it again.")) }
                }
                _ = try await Task.detached { try KnowledgeShelf.shared.take(file,move:true) }.value
                jobs.removeAll { $0.id == id }; keep()
            } catch { try? FileManager.default.removeItem(at:file); fail(id,error.localizedDescription) }
        }
    }
    private nonisolated static func print(of file:URL) async throws -> String {
        try await Task.detached(priority:.utility) {
            let hand = try FileHandle(forReadingFrom:file)
            defer { try? hand.close() }
            var sum = SHA256()
            while try autoreleasepool(invoking:{ guard let piece = try hand.read(upToCount:4 << 20), !piece.isEmpty else { return false }; sum.update(data:piece); return true }) {}
            return sum.finalize().map { String(format:"%02x",$0) }.joined()
        }.value
    }
}
extension KnowledgeDownloads:URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) { await GuardedLine.answer(challenge) }
    nonisolated func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest) async -> URLRequest? { GuardedLine.follow(request) }
    nonisolated func urlSession(_ session:URLSession,downloadTask task:URLSessionDownloadTask,didWriteData bytes:Int64,totalBytesWritten got:Int64,totalBytesExpectedToWrite all:Int64) {
        MainActor.assumeIsolated {
            guard let at = jobs.firstIndex(where:{ $0.id == task.taskDescription }), jobs[at].state == .running else { return }
            guard Date().timeIntervalSince(painted) > 0.25 else { return }
            painted = Date()
            jobs[at].got = got
            if all > 0 { jobs[at].item.bytes = all }
        }
    }
    nonisolated func urlSession(_ session:URLSession,downloadTask task:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        guard let id = task.taskDescription else { return }
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        // iOS removes the file as soon as this returns.
        let held = KnowledgeShelf.folder.appending(path:id + ".part")
        try? FileManager.default.removeItem(at:held)
        let moved = (try? FileManager.default.moveItem(at:location,to:held)) != nil
        MainActor.assumeIsolated { if moved, (200..<300).contains(code) { finish(id,held) } else { try? FileManager.default.removeItem(at:held); fail(id,BrowserAgent.say("The library could not be fetched.")) } }
    }
    nonisolated func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard let error = error as? URLError, let id = task.taskDescription else { return }
        MainActor.assumeIsolated {
            guard let at = jobs.firstIndex(where:{ $0.id == id }) else { return }
            if let data = error.downloadTaskResumeData { try? data.write(to:Self.rest(id)) }
            if error.code == .cancelled { if jobs[at].state == .running { jobs[at].state = .paused } } else { jobs[at].state = .failed; jobs[at].fault = error.localizedDescription }
            keep()
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session:URLSession) { MainActor.assumeIsolated { delivered?(); delivered = nil } }
}
