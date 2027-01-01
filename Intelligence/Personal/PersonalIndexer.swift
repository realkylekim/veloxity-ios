import BackgroundTasks
import Foundation
import Photos
import UIKit

/// Keeps the index current in small steps, and only when the phone can spare it.
@MainActor final class PersonalIndexer {
    static let shared = PersonalIndexer()
    static let changed = Notification.Name("personal.index")
    static let task = "si.veloxity.personal.index", refresh = "si.veloxity.personal.refresh"

    enum State:Equatable { case idle, working, paused, waiting(Reason) }
    enum Reason:Equatable { case heat, power, memory, locked }
    struct Progress:Codable,Equatable { var done = 0; var total = 0; var finished:Date? }

    private(set) var state = State.idle { didSet { if state != oldValue { tell() } } }
    private(set) var photos:Progress = UserDefaults.standard.data(forKey:"personal.photos").flatMap { try? JSONDecoder().decode(Progress.self,from:$0) } ?? Progress() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(photos),forKey:"personal.photos"); tell() }
    }
    private var work:Task<Void,Never>?
    private var synced:[PersonalSource:Date] = [:]
    private var told = Date.distantPast
    private func tell() {
        guard -told.timeIntervalSinceNow > 0.2 || state != .working else { return }
        told = Date()
        NotificationCenter.default.post(name:Self.changed,object:nil)
    }

    /// Why this is a bad moment, if it is one.
    static func strain(background:Bool) -> Reason? {
        let phone = ProcessInfo.processInfo
        if phone.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return .heat }
        if phone.isLowPowerModeEnabled { return .power }
        if MemoryGovernor.shared.snapshot().kernelPressure >= .warning { return .memory }
        return nil
    }

    func start(background:Bool = false) {
        guard work == nil, PersonalSettings.load().on else { return }
        work = Task { [weak self] in
            await self?.run(background)
            self?.work = nil
            if self?.state == .working { self?.state = .idle }
        }
    }
    func stop() { work?.cancel(); work = nil; state = .idle }
    func pause(_ on:Bool) {
        var settings = PersonalSettings.load()
        settings.photos.paused = on
        settings.save()
        if on { stop(); state = .paused } else { state = .idle; start() }
        NotificationCenter.default.post(name:PersonalIntelligence.changed,object:nil)
    }
    func clear(_ source:PersonalSource) async {
        stop()
        await PersonalGraph.shared.forget(source)
        synced[source] = nil
        if source == .photos { photos = Progress(); UserDefaults.standard.removeObject(forKey:Self.versions) }
        tell()
    }

    private func run(_ background:Bool) async {
        let settings = PersonalSettings.load()
        guard !background || settings.background else { return }
        state = .working
        let open = PersonalSource.allCases.filter { settings.mode($0) != .disabled && $0.indexed && $0 != .photos }
        for source in open where synced[source].map({ -$0.timeIntervalSinceNow > 600 }) ?? true {
            guard !Task.isCancelled else { return }
            await sync(source)
        }
        if settings.mode(.photos) != .disabled { await scan(settings.photos,background) }
        await PersonalGraph.shared.save()
        await Meaning.shared.release()
    }
    func sync(_ source:PersonalSource) async {
        guard !Task.isCancelled, PersonalSettings.load().mode(source) != .disabled else { return }
        let provider = PersonalSources.provider(source)
        guard await provider.grant().usable, var facts = try? await provider.facts() else { return }
        guard !Task.isCancelled, PersonalSettings.load().mode(source) != .disabled else { return }
        // Reuse only this source's vectors, even if a paragraph moved to a
        // different chunk. Meaning rechecks the exact input and model revision.
        let saved = await PersonalGraph.shared.all(sources:[source])
        var previous:[Data:Sense] = [:]
        for fact in saved {
            if let sense = fact.sense, let input = sense.input { previous[input] = sense }
        }
        let cache = RetrievalCache()
        let count = source == .documents ? facts.count : min(facts.count,400)
        for start in stride(from:0,to:count,by:32) {
            guard !Task.isCancelled, PersonalSettings.load().mode(source) != .disabled else { return }
            let indices = (start..<min(count,start + 32)).filter { facts[$0].sense == nil }
            let texts = indices.map { index in
                let fact = facts[index]
                return source == .documents ? fact.detail : fact.title + " " + fact.detail
            }
            let known = texts.map { previous[RetrievalCache.fingerprint(Meaning.input($0))] }
            let vectors = await Meaning.shared.vectors(texts,cache:cache,previous:known)
            for (index,vector) in zip(indices,vectors) { facts[index].sense = vector }
        }
        guard !Task.isCancelled, await provider.grant().usable,
              await PersonalGraph.shared.replaceIndexed(facts,source:source) else { return }
        synced[source] = Date()
    }

    private static let versions = "personal.photo.versions"

    private static func photoText(_ fact:PersonalFact) -> String {
        (fact.tags.prefix(8) + [fact.title,String(fact.detail.prefix(300))]).joined(separator:" ")
    }

    /// Refresh legacy vector formats from authorized text only, avoiding any
    /// repeat Vision/OCR work on unchanged photographs.
    private func refreshVectors(_ facts:[PersonalFact],background:Bool) async {
        let stale = await Meaning.shared.staleModels(Set(facts.compactMap { $0.sense?.model }))
        guard !stale.isEmpty else { return }
        let waiting = facts.filter { $0.sense.map { stale.contains($0.model) } == true }
        let cache = RetrievalCache()
        for start in stride(from:0,to:waiting.count,by:8) {
            guard !Task.isCancelled, Self.strain(background:background) == nil,
                  PersonalSettings.load().mode(.photos) != .disabled, await PhotoSource().grant().usable else { return }
            let batch = waiting[start..<min(start+8,waiting.count)]
            let vectors = await Meaning.shared.vectors(batch.map(Self.photoText),cache:cache)
            let updates = zip(batch,vectors).compactMap { fact,vector in vector.map { (fact,$0) } }
            await PersonalGraph.shared.updatePhotoEmbeddings(updates)
        }
    }

    /// Only pictures that are new or were edited since the last time are looked at.
    private func scan(_ rules:PersonalSettings.Photos,_ background:Bool) async {
        guard !rules.paused else { state = .paused; return }
        guard await PhotoSource().grant().usable else { return }
        let assets = await Task.detached(priority:.utility) { PhotoSource.assets(rules) }.value
        let graph = PersonalGraph.shared, known = await graph.all([.photo],sources:[.photos])
        let versions = Dictionary(known.map { ($0.id,$0.changed) },uniquingKeysWith:max), allowed = Set(assets.map { "photo-" + $0.localIdentifier })
        // Deleted, hidden and excluded pictures leave the index with everything drawn from them.
        let gone = known.map(\.id).filter { !allowed.contains($0) }
        let hints = await graph.all(sources:[.photos]).filter { fact in fact.links.contains { $0.relation == .from && gone.contains($0.to) } }.map(\.id)
        await graph.remove(gone + hints)
        let waiting = assets.filter { asset in versions["photo-" + asset.localIdentifier].map { abs($0.timeIntervalSince(asset.modificationDate ?? asset.creationDate ?? $0)) > 1 } ?? true }
        photos = Progress(done:assets.count - waiting.count,total:assets.count,finished:waiting.isEmpty ? Date() : photos.finished)
        var batch:[PersonalFact] = []
        for (index,asset) in waiting.enumerated() {
            guard !Task.isCancelled else { break }
            while let strain = Self.strain(background:background) {
                state = .waiting(strain)
                await graph.put(batch); batch = []
                await graph.save()
                if background { return }
                do { try await Task.sleep(for:.seconds(20)) } catch { return }
            }
            state = .working
            let frames = asset.mediaType == .video ? await PhotoReader.frames(asset) : await PhotoReader.image(asset).map { [$0] } ?? []
            var seen = PhotoReader.Seen(), sensitive = false
            for frame in frames {
                if !rules.sensitive, await PhotoReader.isSensitive(frame) { sensitive = true; break }
                let part = await PhotoReader.look(frame)
                seen.words += part.words; seen.labels += part.labels.filter { !seen.labels.contains($0) }; seen.dates += part.dates; seen.addresses += part.addresses
                seen.faces = max(seen.faces,part.faces); seen.paper = seen.paper ?? part.paper; seen.withheld = seen.withheld || part.withheld
            }
            if sensitive || seen.withheld { seen = PhotoReader.Seen(withheld:true) }
            var fact = PhotoReader.fact(asset,seen)
            if !seen.withheld, !(fact.title + fact.detail).isEmpty { fact.sense = await Meaning.shared.vector(Self.photoText(fact)) }
            batch.append(fact)
            batch += PhotoReader.hints(fact,seen)
            photos.done += 1
            if batch.count >= 40 || index == waiting.count - 1 {
                // The choice can change while a batch is being read.
                guard PersonalSettings.load().mode(.photos) != .disabled else { return }
                await graph.put(batch); batch = []
                await graph.save()
            }
            // The person's own work comes first.
            try? await Task.sleep(for:.milliseconds(background ? 5 : 45))
        }
        if !Task.isCancelled {
            let replaced = Set(waiting.map { "photo-" + $0.localIdentifier })
            await refreshVectors(known.filter { allowed.contains($0.id) && !replaced.contains($0.id) },background:background)
            photos.finished = Date()
        }
    }

    // MARK: In the background

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier:task,using:.main) { job in MainActor.assumeIsolated { shared.handle(job,long:true) } }
        BGTaskScheduler.shared.register(forTaskWithIdentifier:refresh,using:.main) { job in MainActor.assumeIsolated { shared.handle(job,long:false) } }
    }
    static func schedule() {
        let settings = PersonalSettings.load()
        guard settings.on else { BGTaskScheduler.shared.cancelAllTaskRequests(); return }
        if settings.background {
            let long = BGProcessingTaskRequest(identifier:task)
            long.requiresExternalPower = true
            long.earliestBeginDate = Date().addingTimeInterval(3600)
            try? BGTaskScheduler.shared.submit(long)
        }
        if settings.ahead.on {
            let short = BGAppRefreshTaskRequest(identifier:refresh)
            short.earliestBeginDate = Date().addingTimeInterval(45 * 60)
            try? BGTaskScheduler.shared.submit(short)
        }
    }
    private func handle(_ job:BGTask,long:Bool) {
        Self.schedule()
        let work = Task {
            if long { await run(true) }
            await ProactiveEngine.shared.look(background:true)
            job.setTaskCompleted(success:!Task.isCancelled)
        }
        job.expirationHandler = { work.cancel() }
    }
}
