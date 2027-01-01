import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

actor GuestFiles {
    enum Collision:String,Sendable { case error, keepBoth }
    typealias Progress = @Sendable (Double)->Void
    typealias Start = @MainActor @Sendable (String) async throws -> Void
    private let link:any ComputerLink, language:String, start:Start?, scope:String
    private let onProblem:(@Sendable (GuestProblem)->Void)?
    private(set) var lastProblem:GuestProblem?

    init(_ link:any ComputerLink,language:String = SeamText.language,onProblem:(@Sendable (GuestProblem)->Void)? = nil,start:Start? = nil) {
        self.link = link; self.language = language; self.onProblem = onProblem; self.start = start
        scope = (link as? LinuxLink)?.machine ?? UUID().uuidString
    }
    init(link:any ComputerLink,language:String = SeamText.language,onProblem:(@Sendable (GuestProblem)->Void)? = nil,start:Start? = nil) {
        self.init(link,language:language,onProblem:onProblem,start:start)
    }
    func list(_ place:GuestPlace) async throws -> [GuestItem] {
        let reply:Reply
        switch place {
        case .folder(let path): reply = try await ask("list",[path])
        case .applications: reply = try await ask("applications",[language])
        case .trash: reply = try await ask("trashList",[])
        case .recent: return try await ask("recent",[]).items
        case .network:
            reply = try await ask("network",[])
            if reply.items.isEmpty { throw GuestProblem(.unsupported,key:"This Linux has no network browser. You can mount a folder from another computer or reach it over SSH.") }
        case .computer: reply = try await ask("computer",[])
        }
        if !reply.warnings.isEmpty {
            report(GuestProblem(.other,reply.warnings.joined(separator:"\n"),key:"Some file details could not be read."))
        }
        return GuestItem.sorted(reply.items)
    }
    func launch(_ item:GuestItem) async throws {
        guard let program = item.program else { throw GuestProblem(.unsupported,item.name) }
        try await launch(program)
    }
    func launch(_ program:String) async throws {
        guard !program.isEmpty, !program.utf8.contains(0), !program.utf8.contains(47) else { throw GuestProblem(.unsupported,program) }
        do {
            if let start { try await start(program); return }
            guard let agent = (link as? LinuxLink)?.agent else { throw GuestProblem(.unsupported,program) }
            try await agent.call("app.open",["name":.text(program)],seconds:30)
        } catch is CancellationError { throw CancellationError() }
        catch { throw GuestProblem.from(error) }
    }
    func usage(_ path:String) async throws -> (used:Int64,total:Int64) {
        guard let space = try await ask("usage",[path]).space else { throw GuestProblem(.other,path) }
        return space
    }

    @discardableResult func makeFolder(_ path:String,collision:Collision = .error) async throws -> String {
        try await ask("makeFolder",[collision.rawValue,path]).single()
    }
    @discardableResult func makeFile(_ path:String,collision:Collision = .error) async throws -> String {
        try await ask("makeFile",[collision.rawValue,path]).single()
    }
    @discardableResult func rename(_ path:String,to name:String,collision:Collision = .error) async throws -> String {
        try await ask("rename",[collision.rawValue,path,name]).single()
    }
    @discardableResult func copy(_ paths:[String],to folder:String,collision:Collision = .keepBoth,progress:Progress? = nil) async throws -> [String] {
        try await ask("copy",[collision.rawValue,folder]+paths,progress:progress).paths
    }
    @discardableResult func move(_ paths:[String],to folder:String,collision:Collision = .error,progress:Progress? = nil) async throws -> [String] {
        try await ask("move",[collision.rawValue,folder]+paths,progress:progress).paths
    }
    @discardableResult func trash(_ paths:[String]) async throws -> [String] { try await ask("trash",paths).paths }
    @discardableResult func restore(_ item:GuestItem) async throws -> String {
        guard let path = item.path, let original = item.trash?.original else { throw GuestProblem(.missing,item.trash?.info ?? item.name,key:"The original location is missing or invalid.") }
        return try await ask("restore",[path,original]).single()
    }
    func erase(_ item:GuestItem) async throws {
        guard let path = item.path, item.kind != .volume else { throw GuestProblem(.unsupported,item.name) }
        try await erase([path])
    }
    func erase(_ paths:[String]) async throws { _ = try await ask("erase",paths) }
    func empty() async throws { _ = try await ask("empty",[]) }
    func emptyTrash() async throws { try await empty() }

    nonisolated func search(_ text:String,in folder:String,limit:Int = 200) -> AsyncThrowingStream<GuestItem,Error> {
        AsyncThrowingStream { stream in
            let work = Task {
                do {
                    if limit > 0, !text.isEmpty {
                        _ = try await ask("search",[folder,text,String(min(limit,1000))],found:{ stream.yield($0) })
                    }
                    stream.finish()
                } catch { stream.finish(throwing:error) }
            }
            stream.onTermination = { _ in work.cancel() }
        }
    }
    // The next poll runs only when a visible consumer asks for another change.
    nonisolated func watch(_ place:GuestPlace) -> AsyncStream<Void> {
        let poll = Poll()
        return AsyncStream(unfolding:{ await poll.next(self,place) })
    }
    private actor Poll {
        private var last:Data?, stopped = false
        func next(_ files:GuestFiles,_ place:GuestPlace) async -> Void? {
            while !stopped, !Task.isCancelled {
                do {
                    if last != nil { try await Task.sleep(for:.seconds(2)) }
                    let now = try await files.signature(place)
                    let changed = last != nil && last != now
                    last = now
                    if changed { return () }
                } catch is CancellationError { return nil }
                catch {
                    stopped = true
                    await files.report(error)
                    return ()
                }
            }
            return nil
        }
    }
    private func signature(_ place:GuestPlace) async throws -> Data {
        let args:[String]
        switch place {
        case .folder(let path): args = ["folder",path]
        case .trash: args = ["trash"]
        case .applications: args = ["applications"]
        case .recent: args = ["recent"]
        case .computer,.network: args = ["mounts"]
        }
        let run = try await link.run(GuestFilesGuest.signature,input:Self.fields(args),seconds:15) { _,_ in }
        try check(run)
        guard !run.out.isEmpty else { throw GuestProblem(.other,place.name) }
        return run.out
    }
    private func report(_ error:any Error) {
        let problem = GuestProblem.from(error)
        lastProblem = problem; onProblem?(problem)
    }

    // The command contains only the byte count of our own code. Names never pass through shell quoting.
    private static func fields(_ args:[String]) throws -> Data {
        var data = Data()
        for arg in args {
            guard !arg.utf8.contains(0) else { throw GuestProblem(.other,arg) }
            data.append(contentsOf:arg.utf8); data.append(0)
        }
        return data
    }
    private func ask(_ op:String,_ args:[String],progress:Progress? = nil,found:(@Sendable (GuestItem)->Void)? = nil) async throws -> Reply {
        try Task.checkCancellation()
        let source = GuestFilesGuest.source(op), reader = Reader(progress,found)
        let command = "exec /usr/bin/python3 -I -S -c 'import sys;exec(sys.stdin.buffer.read(\(source.count)))'"
        let input = try source + Self.fields([op] + args + ["end"])
        do {
            let run = try await link.run(command,input:input,seconds:["copy","move","erase","empty"].contains(op) ? 3600 : 90) { stream,chunk in
                if stream == 1 { reader.add(chunk) }
            }
            try Task.checkCancellation()
            try check(run)
            return try reader.finish(run.out)
        } catch is CancellationError { throw CancellationError() }
        catch { throw GuestProblem.from(error) }
    }
    private func check(_ run:ComputerRun) throws {
        guard !run.cut else { throw GuestProblem(.offline,key:"It did not answer in time.") }
        guard run.status != 0 || !run.err.isEmpty else { return }
        let message = String(decoding:run.err,as:UTF8.self).split(separator:"\0",maxSplits:1,omittingEmptySubsequences:false)
        let kind:GuestProblem.Kind = switch message.first {
        case "ENOENT": .missing
        case "ENOTDIR": .notFolder
        case "EACCES","EPERM","EROFS","ELOOP": .denied
        case "ENOSPC","EDQUOT": .full
        case "EEXIST","ENOTEMPTY": .exists
        case "ENOTSUP","EOPNOTSUPP","ENOSYS","EXDEV": .unsupported
        case "ENETDOWN","ENETUNREACH","EHOSTDOWN","EHOSTUNREACH","ETIMEDOUT": .offline
        default: run.status == 127 ? .unsupported : .other
        }
        let detail = message.last.map(String.init) ?? ""
        throw GuestProblem(kind,detail.isEmpty ? String(run.status) : detail)
    }
    private struct Reply:Sendable {
        var paths:[String] = [], items:[GuestItem] = [], warnings:[String] = [], space:(Int64,Int64)?
        func single() throws -> String {
            guard paths.count == 1 else { throw GuestProblem(.other) }
            return paths[0]
        }
    }
    // LinuxLink retains only the ends of large replies. Consume complete records as they arrive.
    private final class Reader:@unchecked Sendable {
        let lock = NSLock(), progress:Progress?, found:(@Sendable (GuestItem)->Void)?
        private var pending = Data(), done = false, failed = false, received = false, reply = Reply()
        init(_ progress:Progress?,_ found:(@Sendable (GuestItem)->Void)?) { self.progress = progress; self.found = found }
        func add(_ data:Data) { lock.withLock { consume(data) } }
        private func consume(_ data:Data) {
            received = true
            var rest = data[...]
            while !failed, !rest.isEmpty {
                let end = rest.firstIndex(of:255) ?? rest.endIndex
                pending.append(rest[..<end])
                guard !done, pending.count <= 2<<20 else { failed = true; return }
                guard end != rest.endIndex else { return }
                guard let line = String(data:pending,encoding:.utf8) else { failed = true; return }
                let fields = line.utf8.split(separator:0,omittingEmptySubsequences:false).map { String(decoding:$0,as:UTF8.self) }
                read(fields)
                pending.removeAll(keepingCapacity:true)
                rest = rest[(end+1)...]
            }
        }
        private func read(_ f:[String]) {
            switch (f.first,f.count) {
            case ("done",1): done = true
            case ("path",2): reply.paths.append(f[1])
            case ("warning",3): reply.warnings.append(f[1]+"\n"+f[2])
            case ("progress",2):
                guard let value = Double(f[1]), (0...1).contains(value) else { failed = true; return }
                progress?(value)
            case ("space",3):
                guard let used = Int64(f[1]), let total = Int64(f[2]) else { failed = true; return }
                reply.space = (used,total)
            case ("volume",6):
                guard let used = Int64(f[3]), let total = Int64(f[4]) else { failed = true; return }
                reply.items.append(GuestItem(name:GuestPlace.folder(f[1]).name,path:f[1],kind:.volume,readable:f[5]=="1",summary:f[2],used:used,total:total))
            case ("app",6):
                reply.items.append(GuestItem(name:f[2],path:nil,kind:.program,desktopID:f[1],icon:f[3],summary:f[4],categories:f[5].split(separator:";").map(String.init)))
            case ("item",11):
                guard let kind = GuestItem.Kind(rawValue:f[2]), let size = Int64(f[3]), let stamp = Double(f[4]) else { failed = true; return }
                let name = GuestPlace.folder(f[8].isEmpty ? f[1] : f[8]).name
                var item = GuestItem(name:name,path:f[1],kind:kind,size:size,changed:Date(timeIntervalSince1970:stamp),target:f[5].isEmpty ? nil : f[5],broken:f[6]=="1",hidden:name.utf8.first == 46,readable:f[7]=="1")
                if !f[10].isEmpty { item.trash = .init(original:f[8].isEmpty ? nil : f[8],deleted:Double(f[9]).map(Date.init(timeIntervalSince1970:)),info:f[10]) }
                if let found { found(item) } else { reply.items.append(item) }
            default: failed = true
            }
        }
        func finish(_ fallback:Data) throws -> Reply {
            try lock.withLock {
                if !received { consume(fallback) }
                guard done, !failed, pending.isEmpty else { throw GuestProblem(.other) }
                return reply
            }
        }
    }
}

extension GuestFiles {
    func preview(_ item:GuestItem) async throws -> String? {
        guard item.kind == .file, let path = item.path else { return nil }
        let bytes = try await read(path,limit:1024)
        guard !bytes.contains(0) else { return nil }
        // A complete character may straddle the byte limit.
        for tail in 0...(bytes.count == 1024 ? 3 : 0) {
            if let text = String(data:bytes.dropLast(tail),encoding:.utf8) { return text }
        }
        return nil
    }
    func thumbnail(_ item:GuestItem,pixels:Int) async -> Data? {
        do { return try await thumbnailData(item,pixels:pixels) }
        catch is CancellationError { return nil }
        catch { report(error); return nil }
    }
    func thumbnailData(_ item:GuestItem,pixels:Int) async throws -> Data? {
        let limit:Int64 = 20<<20
        guard item.kind == .file, item.mime.hasPrefix("image/"), let path = item.path,
              item.size > 0, item.size <= limit, pixels > 0 else { return nil }
        guard item.readable else { throw GuestProblem(.denied,path) }
        let side = min(pixels,2048), cache = GuestPictures.shared
        let key = Data(SHA256.hash(data:Data("\(scope)\0\(path)\0\(item.size)\0\(item.changed.timeIntervalSince1970)\0\(side)".utf8))).map { String(format:"%02x",$0) }.joined()
        try Task.checkCancellation()
        if let hit = try await cache.get(key) { return hit }
        let fm = FileManager.default, file = fm.temporaryDirectory.appending(path:UUID().uuidString)
        defer {
            if fm.fileExists(atPath:file.path) {
                do { try fm.removeItem(at:file) } catch { report(error) }
            }
        }
        do {
            // LinuxLink.fetch first calls look, which quotes and splits the path on newlines.
            if path.utf8.contains(where:{ [39,10,13].contains($0) }) {
                try await read(path,limit:Int(limit)).write(to:file)
            } else {
                guard path.utf8.first == 47, !path.utf8.contains(0) else { throw GuestProblem(.other,path) }
                try await link.fetch(path,to:file,most:limit) { _ in !Task.isCancelled }
            }
            try Task.checkCancellation()
            guard try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(item.size) else { throw GuestProblem(.other,path) }
            return try await cache.store(file,key:key,side:side)
        } catch is CancellationError { throw CancellationError() }
        catch { throw GuestProblem.from(error) }
    }
    private func read(_ path:String,limit:Int) async throws -> Data {
        guard path.utf8.first == 47 else { throw GuestProblem(.other,path) }
        let input = try Self.fields([path,String(limit)]), bytes = Bytes()
        let command = #"""
exec /bin/bash -c '
IFS= read -r -d "" p && IFS= read -r -d "" n || exit 1
if [ ! -e "$p" ]; then printf "ENOENT\0%s" "$p" >&2; exit 1; fi
if [ ! -f "$p" ] || [ -L "$p" ] || [ ! -r "$p" ]; then printf "EACCES\0%s" "$p" >&2; exit 1; fi
exec head -c "$n" "$p"'
"""#
        do {
            let run = try await link.run(command,input:input,seconds:60) { stream,data in
                if stream == 1 { bytes.add(data,limit:limit) }
            }
            try check(run)
            return try bytes.value(run.out,limit:limit)
        } catch is CancellationError { throw CancellationError() }
        catch { throw GuestProblem.from(error) }
    }
    private final class Bytes:@unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ chunk:Data,limit:Int) { lock.withLock { if data.count <= limit { data.append(chunk) } } }
        func value(_ fallback:Data,limit:Int) throws -> Data {
            try lock.withLock {
                let result = data.isEmpty ? fallback : data
                guard result.count <= limit else { throw GuestProblem(.other) }
                return result
            }
        }
    }
}

private actor GuestPictures {
    static let shared = GuestPictures()
    private let folder = FileManager.default.temporaryDirectory.appending(path:"GuestPictures",directoryHint:.isDirectory)
    private let memory = NSCache<NSString,NSData>()
    private init() { memory.countLimit = 160; memory.totalCostLimit = 16<<20 }
    func get(_ key:String) throws -> Data? {
        if let hit = memory.object(forKey:key as NSString) { return hit as Data }
        let file = folder.appending(path:key)
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let data = try Data(contentsOf:file)
        memory.setObject(data as NSData,forKey:key as NSString,cost:data.count)
        return data
    }
    func store(_ file:URL,key:String,side:Int) throws -> Data {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:side,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary
        let data = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(file as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 100_000_000 / height,
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,options),
              let output = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { throw GuestProblem(.unsupported) }
        CGImageDestinationAddImage(output,image,nil)
        guard CGImageDestinationFinalize(output) else { throw GuestProblem(.other) }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try (data as Data).write(to:folder.appending(path:key),options:.atomic)
        memory.setObject(data,forKey:key as NSString,cost:data.length)
        try trim()
        return data as Data
    }
    private func trim() throws {
        let keys:Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys))
        let entries = try urls.map { url in (url,try url.resourceValues(forKeys:keys)) }
        var bytes = 0
        for (i,entry) in entries.sorted(by:{ ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }).enumerated() {
            bytes += entry.1.fileSize ?? 0
            if bytes > 96<<20 || i >= 512 { try FileManager.default.removeItem(at:entry.0) }
        }
    }
}
