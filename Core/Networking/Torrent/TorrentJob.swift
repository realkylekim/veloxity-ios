import Foundation
import Observation
import UIKit

/// The one torrent that is being fetched. It is looked for only after the person agreed to it, and it survives the app.
@MainActor @Observable final class TorrentJob {
    #if DEBUG
    // A test on one Mac has its seeder on that same Mac.
    static let shared = TorrentJob(home:ProcessInfo.processInfo.arguments.contains("-debug-torrent-home"))
    #else
    static let shared = TorrentJob()
    #endif
    private struct Saved:Codable { var magnet:Magnet, chosen:Int?, file = "", total:Int64 = 0 }
    private(set) var magnet:Magnet?
    private(set) var state = TorrentFetch.State()
    private(set) var info:TorrentInfo?
    private(set) var running = false
    private(set) var fault:(any Error)?
    /// What was put among the models last.
    private(set) var arrived:LocalModel?
    @ObservationIgnored private var chosen:Int?
    @ObservationIgnored private var fetch:TorrentFetch?
    @ObservationIgnored private var task:Task<Void,Never>?
    @ObservationIgnored private var spare = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var napping = false
    @ObservationIgnored private let place:URL
    @ObservationIgnored private let home:Bool
    @ObservationIgnored private var watch:[any NSObjectProtocol] = []

    init(place:URL = LocalModel.directory.appending(path:"torrent"),home:Bool = false) {
        self.place = place; self.home = home
        if let data = try? Data(contentsOf:note), let saved = try? JSONDecoder().decode(Saved.self,from:data) {
            magnet = saved.magnet; chosen = saved.chosen; state.total = saved.total; state.phase = saved.chosen == nil ? .searching : .running; title = saved.file
        }
        let center = NotificationCenter.default
        watch = [center.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.leave() } },
                 center.addObserver(forName:UIApplication.willEnterForegroundNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.come() } }]
    }
    private var note:URL { place.appending(path:"job") }
    private(set) var title = ""
    var name:String { !title.isEmpty ? title : magnet?.name.isEmpty == false ? magnet!.name : magnet.map { String($0.id.prefix(12)) } ?? "" }
    var part:Double { state.total > 0 ? Double(state.done) / Double(state.total) : 0 }
    var choices:[(index:Int,file:TorrentInfo.File)] { state.phase == .choosing ? (info?.models ?? []).map { ($0,info!.files[$0]) } : [] }

    func start(_ new:Magnet) {
        guard magnet == nil || magnet?.hash == new.hash else { return }
        if magnet == nil { try? FileManager.default.removeItem(at:place); state = .init(); info = nil; chosen = nil; title = "" }
        magnet = new; arrived = nil; keep(); resume()
    }
    func resume() {
        guard let magnet, !running else { return }
        fault = nil; running = true
        let fetch = TorrentFetch(magnet,folder:place,chosen:chosen,home:home) { [weak self] state,info in Task { @MainActor in self?.hear(state,info,magnet) } }
        self.fetch = fetch
        task = Task { [weak self] in
            do {
                let out = try await fetch.run()
                guard let self, self.fetch === fetch else { return }
                let draft = try ModelImport.look(out.url,name:out.name)
                let model = try await ModelImport.take(out.url,draft,digest:out.digest,origin:"magnet:" + magnet.id,move:true)
                self.fetch = nil; self.clear(); self.arrived = model
            } catch {
                guard let self, self.fetch === fetch else { return }
                self.fetch = nil; self.running = false; self.state.rate = 0; self.state.peers = 0
                if !(error is CancellationError) { self.fault = error }
            }
        }
    }
    private func hear(_ state:TorrentFetch.State,_ info:TorrentInfo?,_ from:Magnet) {
        guard running, magnet == from else { return }
        if info != self.info { self.info = info }
        self.state = state
        if chosen == nil, state.phase == .running, let info { chosen = info.files.count == 1 ? 0 : info.models.first; title = chosen.map { info.files[$0].name } ?? ""; keep() }
    }
    func choose(_ index:Int) { guard let info, info.files.indices.contains(index) else { return }; chosen = index; title = info.files[index].name; keep(); let fetch = fetch; Task { await fetch?.choose(index) } }
    func pause() { guard running else { return }; let old = task; fetch = nil; old?.cancel(); running = false; state.rate = 0; state.peers = 0 }
    /// Forgets it and everything that came so far.
    func drop() { let old = task; fetch = nil; old?.cancel(); running = false; clear() }
    private func clear() { running = false; magnet = nil; info = nil; chosen = nil; title = ""; fault = nil; state = .init(); try? FileManager.default.removeItem(at:place) }
    private func keep() {
        guard let magnet else { return }
        try? FileManager.default.createDirectory(at:place,withIntermediateDirectories:true)
        var saved = Saved(magnet:magnet,chosen:chosen,file:title,total:chosen.flatMap { info?.files[$0].length } ?? state.total); saved.file = title
        try? JSONEncoder().encode(saved).write(to:note,options:.atomic)
    }
    // iOS gives a moment after the app has left the screen. Then it waits until the person is back.
    private func leave() {
        guard running, spare == .invalid else { return }
        spare = UIApplication.shared.beginBackgroundTask(withName:"torrent") { [weak self] in MainActor.assumeIsolated { guard let self else { return }; if self.running { self.napping = true; self.pause() }; self.rest() } }
    }
    private func rest() { if spare != .invalid { UIApplication.shared.endBackgroundTask(spare); spare = .invalid } }
    private func come() { rest(); if napping { napping = false; resume() } }
}
