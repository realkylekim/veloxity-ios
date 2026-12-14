import Foundation
import CryptoKit
import UIKit

struct HubRepository:Decodable,Sendable {
    struct Header:Decodable { let architecture:String?; let context_length:Int? }
    struct Metadata:Decodable { let license:String? }
    struct File:Decodable {
        struct LFS:Decodable { let sha256:String;let size:Int64 }
        let rfilename:String
        let lfs:LFS?
    }
    let id:String
    let sha:String?
    let gguf:Header?
    let siblings:[File]?
    let cardData:Metadata?
    var variants:[LocalModel] {
        guard let sha,sha.range(of:"^[a-f0-9]{40}$",options:.regularExpression) != nil else { return [] }
        return (siblings ?? []).compactMap { item -> LocalModel? in
            let name = item.rfilename
            guard name.lowercased().hasSuffix(".gguf"),
                  !name.contains(".."),!name.contains("-of-"),let meta=item.lfs,meta.size > 0,
                  meta.sha256.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { return nil }
            return LocalModel(repo:id,revision:sha,file:name,digest:meta.sha256,size:meta.size,
                architecture:gguf?.architecture ?? "unknown",license:cardData?.license ?? "unknown",context:gguf?.context_length)
        }.sorted { $0.size < $1.size }
    }
    static let mobile = [
        "bartowski/SmolLM2-135M-Instruct-GGUF",
        "bartowski/SmolLM2-360M-Instruct-GGUF",
        "Qwen/Qwen2.5-0.5B-Instruct-GGUF",
        "Qwen/Qwen3-0.6B-GGUF",
        "Null-Guard/Qwen3-0.6B-Uncensored-GGUF"
    ]
    static let featured = mobile + [
        "mradermacher/DeepSeek-V4-Pro-Qwen3.5-4B-UNCENSORED-heretic-GGUF",
        "HauhauCS/Qwen3.5-2B-Uncensored-HauhauCS-Aggressive",
        "HauhauCS/Qwen3.5-9B-Uncensored-HauhauCS-Aggressive",
        "chatrlabs/Qwen-Image-2.1-Uncensored-Omni-Quantized"
    ]
    static let session:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 25
        return URLSession(configuration:config)
    }()
    static func fetch(_ repo:String) async throws -> Self {
        guard repo.range(of:"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$",options:.regularExpression) != nil,!repo.contains("..") else { throw URLError(.badURL) }
        let url = URL(string:"https://huggingface.co/api/models/")!.appendingPathComponent(repo).appending(queryItems:[.init(name:"blobs",value:"true")])
        let (data,response) = try await session.data(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LocalFailure("Repository unavailable or restricted.") }
        let value = try JSONDecoder().decode(Self.self,from:data)
        guard value.id.lowercased() == repo.lowercased() else { throw URLError(.badServerResponse) }
        return value
    }
    static func search(_ query:String) async throws -> [String] {
        struct Result:Decodable { let id:String }
        let url = URL(string:"https://huggingface.co/api/models")!.appending(queryItems:[
            .init(name:"search",value:query),.init(name:"filter",value:"gguf"),.init(name:"limit",value:"24"),.init(name:"sort",value:"downloads")])
        let (bytes,response) = try await session.data(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([Result].self,from:bytes).map(\.id)
    }
}

struct LocalModel:Codable,Sendable,Equatable {
    let repo,revision,file,digest:String
    let size:Int64
    let architecture,license:String
    let context:Int?
    static let directory = URL.applicationSupportDirectory.appendingPathComponent("LocalModels",isDirectory:true)
    var url:URL { Self.directory.appendingPathComponent(digest+".gguf") }
    var integrityKey:String { "local.integrity."+digest }
    var invalid:Bool { UserDefaults.standard.integer(forKey:integrityKey) < 0 }
    var verified:Bool { UserDefaults.standard.integer(forKey:integrityKey) > 0 }
    var download:URL { URL(string:"https://huggingface.co")!.appendingPathComponent(repo).appendingPathComponent("resolve").appendingPathComponent(revision).appendingPathComponent(file) }
    var name:String { String(repo.split(separator:"/").last ?? "") }
    var quant:String {
        let stem = String(file.dropLast(5)).uppercased()
        guard let range = stem.range(of:#"(?:I?Q[0-9][A-Z0-9_]*|BF16|F16|F32)$"#,options:.regularExpression) else { return "Unknown" }
        return String(stem[range])
    }
    var adapter:Bool { file.lowercased().contains("mmproj") }
    var vision:Self? {
        Self.installed.first { $0.adapter && !$0.invalid && $0.repo == repo && $0.revision == revision && $0.issue == nil && FileManager.default.fileExists(atPath:$0.url.path) }
    }
    var priority:Int { issue != nil ? 3 : adapter ? 2 : quant == "Q4_K_M" ? 0 : 1 }
    var issue:String? {
        if adapter && !["qwen35","gemma3"].contains(architecture) { return "Unsupported vision adapter" }
        guard ["llama","qwen2","qwen3","qwen35","gemma3","phi3","smollm3"].contains(architecture) else { return "Unsupported architecture · " + architecture }
        guard ["apache-2.0","mit","bsd-3-clause","cc-by-4.0","cc0-1.0"].contains(license.lowercased()) else { return "License requires review · " + license }
        guard ["Q4_K_M","Q4_K_S","Q4_0","Q4_1","Q5_K_M","Q5_K_S","Q6_K","Q8_0","Q3_K_M","Q2_K","IQ4_XS","IQ4_NL","BF16","F16","F32"].contains(quant) else { return "Unsupported quantization" }
        return nil
    }
    func estimate(_ d:DeviceProfile)->Int64 {
        max(d.estimate(size),report?.memoryDelta ?? 0)
    }
    func grade(_ d:DeviceProfile,installed:Bool)->String {
        guard issue == nil, estimate(d) < d.physical else { return "Incompatible" }
        guard d.fits(size),d.available == 0 || estimate(d) < d.available,d.thermal.rawValue < 2,installed || d.storage > size + 256_000_000 else { return "Limited" }
        guard let report, report.machine == d.hardware else { return "Unverified" }
        guard report.thermal != "Critical",report.thermal != "Serious" else { return "Limited" }
        guard report.speed != nil else { return "Compatible" }
        return estimate(d) < d.physical/3 && d.thermal == .nominal ? "Recommended" : "Compatible"
    }
    var report:LocalRun? {
        guard let data = UserDefaults.standard.data(forKey:"bench."+digest) else { return nil }
        return try? JSONDecoder().decode(LocalRun.self,from:data)
    }
    func record(_ run:LocalRun) {
        UserDefaults.standard.set(try? JSONEncoder().encode(run),forKey:"bench."+digest)
    }
    static var enabled:Bool { UserDefaults.standard.bool(forKey:"independentLocalMode") }
    static var installed:[Self] {
        get { (try? JSONDecoder().decode([Self].self,from:UserDefaults.standard.data(forKey:"local.models") ?? Data())) ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue),forKey:"local.models") }
    }
    static var selected:Self? {
        get {
            guard let key = UserDefaults.standard.string(forKey:"local.selected") else { return nil }
            return installed.first { $0.digest == key && !$0.invalid && !$0.adapter && $0.issue == nil && FileManager.default.fileExists(atPath:$0.url.path) }
        }
        set {
            UserDefaults.standard.set(newValue?.digest,forKey:"local.selected")
            Task(priority:.utility) { await LocalEngine.shared.prepareSelection() }
        }
    }
    func verify(_ file:URL) throws {
        guard try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(size) else { throw LocalFailure("Incomplete download.") }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        guard try handle.read(upToCount:4) == Data("GGUF".utf8) else { throw LocalFailure("Not a GGUF file.") }
        try handle.seek(toOffset:0)
        var hash = SHA256()
        while let block = try handle.read(upToCount:1<<20), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data:block)
        }
        guard hash.finalize().map({String(format:"%02x",$0)}).joined() == digest else { throw LocalFailure("Checksum mismatch. Download again.") }
    }
}

@MainActor final class ModelTransfers:NSObject,URLSessionDownloadDelegate {
    static let shared = ModelTransfers()
    static let identifier = "xythera.chat.models.v1"
    static let changed = Notification.Name("local.transfer")
    var completion:(()->Void)?
    private var active:URLSessionDownloadTask?
    private var record:LocalModel? {
        didSet { UserDefaults.standard.set(record.flatMap{try? JSONEncoder().encode($0)},forKey:"local.transfer") }
    }
    var current:LocalModel? { record }
    private(set) var progress:Double = 0
    private(set) var verifying = false
    private(set) var error:String?
    var running:Bool { active != nil || verifying }
    private lazy var session:URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier:Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.isDiscretionary = false
        return URLSession(configuration:config,delegate:self,delegateQueue:.main)
    }()
    private var partial:URL { LocalModel.directory.appendingPathComponent("resume") }
    private var staged:URL { LocalModel.directory.appendingPathComponent("verifying") }
    private override init() {
        record = try? JSONDecoder().decode(LocalModel.self,from:UserDefaults.standard.data(forKey:"local.transfer") ?? Data())
        super.init()
        do {
            var dir = LocalModel.directory
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try dir.setResourceValues(options)
        } catch { self.error = error.localizedDescription }
        if record != nil { reconnect() }
    }
    func reconnect() {
        session.getAllTasks { tasks in
            Task { @MainActor in
                if self.active == nil, let model = self.record {
                    self.active = tasks.first { $0.taskDescription == model.digest } as? URLSessionDownloadTask
                    if self.active == nil && !self.verifying && FileManager.default.fileExists(atPath:self.staged.path) { self.verify(model) }
                    self.notify()
                }
            }
        }
    }
    func notify() { NotificationCenter.default.post(name:Self.changed,object:nil) }
    func start(_ model:LocalModel) {
        guard !running, model.issue == nil, record == nil || record == model else { return }
        guard DeviceProfile().storage > model.size+256_000_000 else { error = L10n.string("common.local.not_enough_storage", table: .common); notify(); return }
        error = nil
        record = model
        progress = 0
        if let data = try? Data(contentsOf:partial) {
            active = session.downloadTask(withResumeData:data)
            try? FileManager.default.removeItem(at:partial)
        } else { active = session.downloadTask(with:model.download) }
        active?.taskDescription = model.digest
        active?.resume()
        notify()
    }
    func pause() {
        guard let task = active else { return }
        task.cancel { data in
            Task { @MainActor in
                guard self.active === task else { return }
                if let data { try? data.write(to:self.partial,options:.atomic) }
                self.active = nil
                self.notify()
            }
        }
    }
    func discard() {
        guard !verifying else { return }
        active?.cancel()
        active = nil
        record = nil
        error = nil
        progress = 0
        try? FileManager.default.removeItem(at:partial)
        notify()
    }
    nonisolated func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didWriteData bytesWritten:Int64,totalBytesWritten:Int64,totalBytesExpectedToWrite:Int64) {
        MainActor.assumeIsolated {
            guard let model = record,downloadTask.taskDescription == model.digest else { return }
            if totalBytesWritten > model.size {
                downloadTask.cancel()
                active = nil
                error = L10n.string("common.local.unexpected_download_size", table: .common)
                notify()
                return
            }
            let fraction = Double(totalBytesWritten)/Double(model.size)
            if abs(fraction-progress) >= 0.01 { progress = fraction; notify() }
        }
    }
    nonisolated func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        MainActor.assumeIsolated {
            guard let model = record,downloadTask.taskDescription == model.digest else { return }
            active = nil
            do {
                guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 || response.statusCode == 206 else { throw URLError(.badServerResponse) }
                try FileManager.default.moveItem(at:location,to:staged)
                verify(model)
            } catch { self.error = error.localizedDescription; notify() }
        }
    }
    private func verify(_ model:LocalModel) {
        verifying = true
        notify()
        let file = staged
        Task {
            defer { verifying = false; notify(); finishEvents() }
            do {
                try await Task.detached(priority:.utility) { try model.verify(file) }.value
                if FileManager.default.fileExists(atPath:model.url.path) {
                    _ = try FileManager.default.replaceItemAt(model.url,withItemAt:file)
                } else { try FileManager.default.moveItem(at:file,to:model.url) }
                UserDefaults.standard.set(1,forKey:model.integrityKey)
                LocalModel.installed = LocalModel.installed.filter{$0.digest != model.digest} + [model]
                record = nil
                progress = 0
                TouchFeedback.shared.play(.confirm)
            } catch {
                try? FileManager.default.removeItem(at:file)
                self.error = error.localizedDescription
            }
        }
    }
    nonisolated func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            guard task.taskDescription == record?.digest,active == nil || active === task else { return }
            if (error as NSError).code == NSURLErrorCancelled { return }
            active = nil
            if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data { try? data.write(to:partial,options:.atomic) }
            self.error = error.localizedDescription
            notify()
        }
    }
    private var delivered = false
    private func finishEvents() {
        guard delivered,!verifying, let completion else { return }
        delivered = false
        self.completion = nil
        completion()
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session:URLSession) {
        MainActor.assumeIsolated { delivered = true; finishEvents() }
    }
}
