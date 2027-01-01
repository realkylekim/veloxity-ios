import Foundation
import CryptoKit

/// The small manifest is the commit point. Interrupted writes may leave orphan
/// blobs but can never publish a partially serialized inference as a trial.
enum TuningRegistry {
    private struct TrialKey: Hashable {
        let candidate, seed: Int
        let example: String
        init(_ row:TuningRecord) {
            candidate = row.candidate
            seed = row.seed
            example = row.example.id
        }
    }

    private struct Manifest: Codable {
        let schema: Int
        let experiment: TuningExperiment
        let records: [UUID]
        let hashes: [String]
    }

    private static let encoder: JSONEncoder = {
        let value = JSONEncoder()
        value.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        return value
    }()

    private static func root(_ model:LocalModel) -> URL {
        let key = SHA256.hash(data:Data(model.digest.utf8)).map { String(format:"%02x",$0) }.joined()
        return URL.applicationSupportDirectory.appending(path:"InferenceLab/\(key)",directoryHint:.isDirectory)
    }

    static func history(_ model:LocalModel) -> [UUID] {
        let files = (try? FileManager.default.contentsOfDirectory(at:root(model),
            includingPropertiesForKeys:[.creationDateKey])) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted {
            let a = try? $0.resourceValues(forKeys:[.creationDateKey]).creationDate
            let b = try? $1.resourceValues(forKeys:[.creationDateKey]).creationDate
            return (a ?? .distantPast) > (b ?? .distantPast)
        }.compactMap { UUID(uuidString:$0.deletingPathExtension().lastPathComponent) }
    }

    static func load(_ id:UUID,model:LocalModel) throws -> TuningExperiment {
        let directory = root(model)
        let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:directory.appendingPathComponent(id.uuidString+".json")))
        var e = manifest.experiment
        guard e.corpus == nil || (e.dataset == e.corpus?.identity && e.task == e.corpus?.cases.first?.task),
              manifest.schema == 1, e.id == id, e.model == model, e.records.isEmpty,
              Set(manifest.records).count == manifest.records.count, manifest.records.count == manifest.hashes.count
        else { throw CocoaError(.fileReadCorruptFile) }
        var completed = Set<TrialKey>()
        for (key,hash) in zip(manifest.records,manifest.hashes) {
            let data = try Data(contentsOf:directory.appendingPathComponent(key.uuidString+".trial"))
            guard Data(SHA256.hash(data:data)).base64EncodedString() == hash else { throw CocoaError(.fileReadCorruptFile) }
            let row = try JSONDecoder().decode(TuningRecord.self,from:data)
            guard row.id == key, e.candidates.indices.contains(row.candidate),
                  completed.insert(TrialKey(row)).inserted,
                  row.example.task == e.task, row.tuning.seed == row.seed, e.seeds.contains(row.seed) else { throw CocoaError(.fileReadCorruptFile) }
            e.records.append(row)
        }
        if e.status == .running {
            e.status = .paused
            e.stopReason = "interrupted"
            e.interrupted(.interrupted)
        }
        return e
    }

    static func save(_ experiment:TuningExperiment) throws {
        guard Set(experiment.records.map(TrialKey.init)).count == experiment.records.count,
              Set(experiment.records.map(\.id)).count == experiment.records.count
        else { throw CocoaError(.fileWriteUnknown) }
        var directory = root(experiment.model)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let url = directory.appendingPathComponent(experiment.id.uuidString+".json")
        var ids = [UUID](), hashes = [String]()
        if FileManager.default.fileExists(atPath:url.path) {
            let old = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:url))
            ids = old.records
            hashes = old.hashes
            let original = old.experiment
            guard old.schema == 1, ids.count == hashes.count,
                  original.id == experiment.id, original.model == experiment.model,
                  original.task == experiment.task, original.dataset == experiment.dataset,
                  original.evaluator == experiment.evaluator, original.runtime == experiment.runtime,
                  original.search == experiment.search, original.goal == experiment.goal,
                  original.seeds == experiment.seeds, original.baseline == experiment.baseline,
                  experiment.candidates.starts(with:original.candidates),
                  original.finalist == nil || original.finalist == experiment.finalist,
                  original.status != .completed || experiment.status == .completed,
                  old.records.count <= experiment.records.count,
                  zip(old.records,experiment.records).allSatisfy({ $0 == $1.id }),
                  old.experiment.status != .completed || experiment.records.count == ids.count
            else { throw CocoaError(.fileWriteUnknown) }
        }
        for row in experiment.records.dropFirst(ids.count) {
            let data = try encoder.encode(row)
            let file = directory.appendingPathComponent(row.id.uuidString+".trial")
            if FileManager.default.fileExists(atPath:file.path) {
                guard try Data(contentsOf:file) == data else { throw CocoaError(.fileWriteFileExists) }
            } else { try data.write(to:file,options:[.withoutOverwriting,.completeFileProtection]) }
            ids.append(row.id)
            hashes.append(Data(SHA256.hash(data:data)).base64EncodedString())
        }
        var snapshot = experiment
        snapshot.records.removeAll()
        let manifest = Manifest(schema:1,experiment:snapshot,records:ids,hashes:hashes)
        try encoder.encode(manifest).write(to:url,options:[.atomic,.completeFileProtection])
    }

    static func export(_ e:TuningExperiment) throws -> [URL] {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(e.id.uuidString)
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
        let files = ["experiment.json","configurations.json","evaluation.csv"].map { base.appendingPathComponent($0) }
        try encoder.encode(e).write(to:files[0],options:[.atomic,.completeFileProtection])
        try encoder.encode(e.candidates).write(to:files[1],options:[.atomic,.completeFileProtection])
        var csv = "trial,candidate,case,split,language,seed,score,rejected,ttft_s,first_visible_s,tokens,tok_s,prefill_tok_s,peak_bytes,p50_s,p95_s,p99_s,elapsed_s,thermal\n"
        func number(_ x:Double?) -> String { x.map { String($0) } ?? "" }
        for row in e.records {
            let run = row.run
            let stats = TuningAnalysis.summary(run.interTokenSeconds ?? [])
            var cells = [row.id.uuidString,String(row.candidate),row.example.id,row.example.split.rawValue,row.example.language,String(row.seed)]
            cells += [number(row.score.value),String(row.score.rejected),number(run.seconds),number(run.firstVisibleSeconds)]
            cells += [String(run.tokens),number(run.speed),number(run.prefillSpeed),run.peakBytes.map { String($0) } ?? ""]
            cells += [number(stats?.median),number(stats?.p95),number(stats?.p99),number(run.elapsed),run.thermal]
            csv += cells.map { "\"" + $0.replacingOccurrences(of:"\"",with:"\"\"") + "\"" }.joined(separator:",") + "\n"
        }
        try Data(csv.utf8).write(to:files[2],options:[.atomic,.completeFileProtection])
        return files
    }
}
