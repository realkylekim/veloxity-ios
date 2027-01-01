import CryptoKit
import Foundation

/// Dot OS on this device: the image that comes with the app, and the disks made of it. Copies share their data with the
/// original until one of them changes, because the file system of the device works that way.
actor LinuxDisk {
    static let shared = LinuxDisk()
    struct Snapshot:Codable,Identifiable,Equatable,Sendable { var id = UUID(); var name:String; var at = Date(); var own:Bool? }

    private let root:URL
    init(root:URL = ComputerBook.folder) { self.root = root }
    nonisolated static func home(_ id:UUID,in root:URL = ComputerBook.folder) -> URL { root.appending(path:id.uuidString,directoryHint:.isDirectory) }
    nonisolated static func disk(_ id:UUID,box:Bool = false,in root:URL = ComputerBook.folder) -> URL { home(id,in:root).appending(path:box ? "box" : "disk",directoryHint:.isDirectory) }
    nonisolated static func present(_ id:UUID) -> Bool { FileManager.default.fileExists(atPath:disk(id).appending(path:"meta.db").path) }

    private final class Watch { let moved:@Sendable (Double)->Void; init(_ moved:@escaping @Sendable (Double)->Void) { self.moved = moved } }
    private static func matches(_ file:URL,_ sum:String) -> Bool {
        guard let data = try? Data(contentsOf:file,options:.mappedIfSafe) else { return false }
        return SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() == sum
    }
    /// Can be made again, so it does not belong in a backup.
    private static func unsaved(_ url:URL) { var url = url, values = URLResourceValues(); values.isExcludedFromBackup = true; try? url.setResourceValues(values) }

    /// From the image of the app, or from one that the person brought.
    func make(_ id:UUID,from file:URL? = nil,moved:@escaping @Sendable (Double)->Void) throws {
        sweep()
        guard let archive = file ?? LinuxDesktop.image, file != nil || Self.matches(archive,LinuxDesktop.release.sha256) else { throw ComputerFault.image }
        if let free = try? root.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < 400_000_000 { throw ComputerFault.space }
        let home = Self.home(id,in:root), fresh = home.appending(path:"new"), disk = Self.disk(id,in:root)
        try? FileManager.default.removeItem(at:fresh)
        try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
        Self.unsaved(home)
        var why = [CChar](repeating:0,count:300)
        let watch = Unmanaged.passRetained(Watch(moved))
        defer { watch.release() }
        // The image of the app is unpacked once. Every computer made of it shares those files until it changes one.
        let own = file == nil, base = Self.base(in:root)
        if !own || !FileManager.default.fileExists(atPath:base.appending(path:"meta.db").path) {
            let to = own ? base.appendingPathExtension("new") : fresh
            if own { try? FileManager.default.removeItem(at:base.deletingLastPathComponent()); try FileManager.default.createDirectory(at:base.deletingLastPathComponent(),withIntermediateDirectories:true); Self.unsaved(base.deletingLastPathComponent()) }
            let state = VXLinuxImport(archive.path,to.path,{ context,share in
                Unmanaged<Watch>.fromOpaque(context!).takeUnretainedValue().moved(share); return 1
            },watch.toOpaque(),&why,why.count)
            guard state >= 0 else { try? FileManager.default.removeItem(at:to); throw AgentProblem(String(cString:why)) }
            if own { try FileManager.default.moveItem(at:to,to:base) }
        }
        if own { try Self.copy(base,fresh); Self.mark(id,in:root); moved(1) }
        guard FileManager.default.fileExists(atPath:fresh.appending(path:"data/usr/bin/env").path) else { try? FileManager.default.removeItem(at:fresh); throw AgentProblem("There is no Linux in this file.") }
        try? FileManager.default.removeItem(at:disk)
        try FileManager.default.moveItem(at:fresh,to:disk)
    }
    /// Dot OS as it came with this version of the app, unpacked and never started. Read only for everybody.
    static func base(in root:URL = ComputerBook.folder) -> URL { root.appending(path:"base/" + String(LinuxDesktop.release.sha256.prefix(16)),directoryHint:.isDirectory) }
    /// Whoever starts it next gives it an identity of its own.
    private static func mark(_ id:UUID,box:Bool = false,in root:URL) { try? Data().write(to:home(id,in:root).appending(path:box ? "new-box" : "new-disk")) }
    /// The whole disk as one file that another device can start from. The machine has to be off.
    func pack(_ id:UUID,to file:URL,moved:@escaping @Sendable (Double)->Void) throws {
        try Self.rest(id)
        var why = [CChar](repeating:0,count:300)
        let watch = Unmanaged.passRetained(Watch(moved))
        defer { watch.release() }
        try? FileManager.default.removeItem(at:file)
        let state = VXLinuxExport(Self.disk(id,in:root).path,file.path,{ context,share in Unmanaged<Watch>.fromOpaque(context!).takeUnretainedValue().moved(share); return Task.isCancelled ? 0 : 1 },watch.toOpaque(),&why,why.count)
        guard state >= 0 else { try? FileManager.default.removeItem(at:file); throw AgentProblem(String(cString:why)) }
    }
    /// What still runs keeps its disk until the next Linux is set up, and is marked until then.
    func remove(_ id:UUID) {
        let home = Self.home(id,in:root)
        if LinuxLink.rests(id), LinuxLink.rests(id,box:true) { try? FileManager.default.removeItem(at:home) } else { try? Data().write(to:home.appending(path:"gone")) }
    }
    private func sweep() {
        for one in (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? [] {
            if let id = UUID(uuidString:one.lastPathComponent), FileManager.default.fileExists(atPath:one.appending(path:"gone").path) { remove(id) }
        }
    }

    // MARK: Points in time. The machine has to be off for all of these.

    private func list(_ id:UUID) -> URL { Self.home(id,in:root).appending(path:"snapshots.json") }
    private static func rest(_ id:UUID) throws { guard LinuxLink.rests(id) else { throw AgentProblem(L10n.string("Its programs have not ended yet. Try again in a moment.",table:.computer)) } }
    func snapshots(_ id:UUID) -> [Snapshot] { ((try? Data(contentsOf:list(id))).flatMap { try? JSONDecoder().decode([Snapshot].self,from:$0) } ?? []).sorted { $0.at > $1.at } }
    private func place(_ id:UUID,_ snapshot:UUID) -> URL { Self.home(id,in:root).appending(path:"points/" + snapshot.uuidString,directoryHint:.isDirectory) }
    private static func copy(_ from:URL,_ to:URL) throws {
        try? FileManager.default.removeItem(at:to)
        try FileManager.default.createDirectory(at:to.deletingLastPathComponent(),withIntermediateDirectories:true)
        guard clonefile(from.path,to.path,0) == 0 else { throw errno == ENOSPC ? ComputerFault.space : AgentProblem("The disk could not be copied: " + String(cString:strerror(errno))) }
    }
    /// Once a day, before it starts. Only the last three of these are kept. What the person kept is never touched.
    func daily(_ id:UUID,name:String) throws {
        let own = snapshots(id).filter { $0.own == true }
        if let last = own.first, last.at > Date().addingTimeInterval(-86_400) { return }
        _ = try snapshot(id,name:name,own:true)
        for old in own.dropFirst(2) { try forget(id,old.id) }
    }
    func snapshot(_ id:UUID,name:String,own:Bool? = nil) throws -> Snapshot {
        try Self.rest(id)
        let point = Snapshot(name:name,own:own)
        try Self.copy(Self.disk(id,in:root),place(id,point.id))
        try JSONEncoder().encode(snapshots(id) + [point]).write(to:list(id),options:.atomic)
        return point
    }
    /// What is there now is kept as a point of its own, so going back can be undone.
    func restore(_ id:UUID,to snapshot:UUID,keeping name:String) throws {
        try Self.rest(id)
        guard snapshots(id).contains(where:{ $0.id == snapshot }) else { throw AgentProblem("There is no such snapshot.") }
        _ = try self.snapshot(id,name:name)
        let fresh = Self.home(id,in:root).appending(path:"new"), disk = Self.disk(id,in:root)
        try Self.copy(place(id,snapshot),fresh)
        _ = try FileManager.default.replaceItemAt(disk,withItemAt:fresh)
    }
    func forget(_ id:UUID,_ snapshot:UUID) throws {
        try? FileManager.default.removeItem(at:place(id,snapshot))
        try JSONEncoder().encode(snapshots(id).filter { $0.id != snapshot }).write(to:list(id),options:.atomic)
    }
    func clone(_ id:UUID,to other:UUID) throws { try Self.rest(id); try Self.copy(Self.disk(id,in:root),Self.disk(other,in:root)); Self.unsaved(Self.home(other,in:root)); Self.mark(other,in:root) }
    /// A copy to try things in. Nothing done there reaches the real disk.
    func box(_ id:UUID,fresh:Bool = false) throws {
        let box = Self.disk(id,box:true,in:root)
        if fresh || !FileManager.default.fileExists(atPath:box.appending(path:"meta.db").path) { try Self.rest(id); guard LinuxLink.rests(id,box:true) else { throw ComputerFault.other }; try Self.copy(Self.disk(id,in:root),box); Self.mark(id,box:true,in:root) }
    }
    /// What the files take up. Copies count in full although they share their data, so this is the most it can be.
    func size(_ url:URL) -> Int64 {
        guard let all = FileManager.default.enumerator(at:url,includingPropertiesForKeys:[.totalFileAllocatedSizeKey]) else { return 0 }
        return all.reduce(0) { $0 + Int64((($1 as? URL)?.resourceValuesOrNil(.totalFileAllocatedSizeKey)?.totalFileAllocatedSize) ?? 0) }
    }
    func size(_ id:UUID) -> Int64 { size(Self.disk(id,in:root)) }
}
private extension URL { func resourceValuesOrNil(_ key:URLResourceKey) -> URLResourceValues? { try? resourceValues(forKeys:[key]) } }
