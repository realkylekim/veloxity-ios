import Foundation

/// The things on this device that could be passed on, and the place for things that arrive.
struct MeshItem:Identifiable,Equatable,Sendable {
    let id:String, kind:MeshParcel.Kind, title:String, license:String, version:String, source:String
    var details:[String:String] = [:]
    let files:[File]
    struct File:Equatable,Sendable { let name:String, url:URL }
    var bytes:Int64 { files.reduce(0) { $0 + Int64((try? $1.url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0) } }
    var free:Bool { MeshLicense.free(license) && (kind != .model && kind != .vision || LocalModel.supportedLicenses.contains(license.lowercased())) }
}

enum MeshCatalog {
    static var home:URL { URL.applicationSupportDirectory.appending(path:"StarMesh") }
    static var library:URL { home.appending(path:"Library") }
    private static var shelf:URL { home.appending(path:"Shelf") }

    // MARK: What is here

    static func items() -> [MeshItem] {
        let models = LocalModel.installed.filter { !$0.invalid && FileManager.default.fileExists(atPath:$0.url.path) }.map { m in
            MeshItem(id:"model." + m.digest,kind:m.adapter ? .vision : .model,title:m.name,license:m.license,version:String(m.revision.prefix(12)),source:m.origin == nil ? "huggingface.co/" + m.repo : "",
                     details:["origin":m.origin == nil ? "" : "file","repo":m.repo,"revision":m.revision,"file":m.file,"digest":m.digest,"architecture":m.architecture,"context":m.context.map(String.init) ?? "","weights":m.parameterTotal.map(String.init) ?? "","quant":m.quant],files:[.init(name:m.digest + ".gguf",url:m.url)])
        }
        let books = KnowledgeShelf.shared.all.filter { FileManager.default.fileExists(atPath:$0.url.path) }.map { b in
            MeshItem(id:"library." + b.id.uuidString,kind:.library,title:b.title,license:b.license.isEmpty && b.wiki ? "CC-BY-SA-4.0" : b.license,version:b.edition,source:b.creator,
                     details:["name":b.name,"language":b.language,"about":String(b.about.prefix(300))],files:[.init(name:b.id.uuidString + ".zim",url:b.url)])
        }
        return models + books + voices() + kept()
    }
    /// The voices of the app whose makers let them be passed on.
    private static let packs:[(pack:ModelPack,title:String,license:String,source:String)] = [(.speech,"Kokoro 82M","apache-2.0","huggingface.co/hexgrad/Kokoro-82M")]
    private static func voices() -> [MeshItem] {
        let files = ModelFiles.shared
        guard let manifest = files.manifest else { return [] }
        return packs.compactMap { one in
            let list = manifest.packs[one.pack.rawValue] ?? []
            // Only what was downloaded by its checksum. A copy built from source is not the same thing.
            guard !list.isEmpty, files.isInstalled(one.pack), list.allSatisfy({ FileManager.default.fileExists(atPath:files.root.appending(path:$0.path).path) }) else { return nil }
            return MeshItem(id:"voice." + one.pack.rawValue,kind:.voice,title:one.title,license:one.license,version:String(MeshCode.hash(Data(list.map(\.digest).joined().utf8)).hex.prefix(12)),source:one.source,
                            details:["pack":one.pack.rawValue],files:list.map { .init(name:$0.path.replacing("/",with:":"),url:files.root.appending(path:$0.path)) })
        }
    }
    private struct Label:Codable { var kind:MeshParcel.Kind, title:String, license:String, version:String, source:String, name:String }
    /// Adapters, embeddings and other files that were put into StarMesh by hand or came over it.
    private static func kept() -> [MeshItem] {
        ((try? FileManager.default.contentsOfDirectory(at:library,includingPropertiesForKeys:nil)) ?? []).compactMap { folder in
            guard let data = try? Data(contentsOf:folder.appending(path:"label")), let label = MeshCode.open(Label.self,data) else { return nil }
            let url = folder.appending(path:label.name)
            guard FileManager.default.fileExists(atPath:url.path) else { return nil }
            return MeshItem(id:"kept." + folder.lastPathComponent,kind:label.kind,title:label.title,license:label.license,version:label.version,source:label.source,files:[.init(name:label.name,url:url)])
        }
    }
    static func keep(_ file:URL,kind:MeshParcel.Kind,title:String,license:String,version:String = "",source:String = "",move:Bool,id:String = UUID().uuidString) throws -> URL {
        let folder = library.appending(path:id)
        try? FileManager.default.removeItem(at:folder); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let name = String(file.lastPathComponent.replacing("/",with:"-").prefix(160)), to = folder.appending(path:name)
        if move { try FileManager.default.moveItem(at:file,to:to) } else { try FileManager.default.copyItem(at:file,to:to) }
        try MeshCode.pack(Label(kind:kind,title:title,license:license,version:version,source:source,name:name)).write(to:folder.appending(path:"label"),options:.atomic)
        return to
    }
    static func remove(_ item:MeshItem) { if item.id.hasPrefix("kept.") { try? FileManager.default.removeItem(at:library.appending(path:item.id.dropFirst(5))) } }

    // MARK: Making a parcel

    private struct Kept:Codable { let mark:String, parcel:MeshParcel }
    private static func mark(_ item:MeshItem) -> String { item.files.map { file in let v = try? file.url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]); return "\(file.name) \(v?.fileSize ?? 0) \(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)" }.joined(separator:"\n") }
    private static func place(_ id:String) -> URL { shelf.appending(path:MeshCode.hash(Data(id.utf8)).hex) }
    /// Reading a whole model takes a while, so it is done once. What came from someone else keeps the signature it came with.
    static func parcel(_ item:MeshItem,keys:MeshKeys,name:String,progress:@escaping @Sendable (Double)->Void = { _ in }) throws -> MeshParcel {
        let mark = mark(item)
        if let data = try? Data(contentsOf:place(item.id)), let old = MeshCode.open(Kept.self,data), old.mark == mark, old.parcel.sound { return old.parcel }
        var parcel = try MeshParcel.make(item.files.map { ($0.name,$0.url) },kind:item.kind,title:item.title,progress:progress)
        parcel.version = item.version; parcel.license = item.license; parcel.source = item.source; parcel.details = item.details
        if let digest = item.details["digest"], parcel.files[0].sum.hex != digest { throw LocalFailure("Checksum mismatch. Download again.") }
        parcel.sign(keys,name)
        remember(parcel,item.id,mark)
        return parcel
    }
    /// The checksum of what something holds, the same on every device: of the one file of a model, else of all files together.
    static func sum(_ details:[String:String],_ parcel:String) -> Data? { digits(details["digest"] ?? "") ?? digits(parcel) }
    static func sum(_ item:MeshItem) -> Data? { digits(item.details["digest"] ?? "") ?? (try? Data(contentsOf:place(item.id))).flatMap { MeshCode.open(Kept.self,$0) }.flatMap { $0.mark == mark(item) ? digits($0.parcel.id) : nil } }
    private static func digits(_ hex:String) -> Data? {
        let all = Array(hex.utf8); guard all.count == 64 else { return nil }
        let out = stride(from:0,to:64,by:2).compactMap { UInt8(String(decoding:all[$0..<$0 + 2],as:UTF8.self),radix:16) }; return out.count == 32 ? Data(out) : nil
    }
    static func ready(_ item:MeshItem) -> Bool { (try? Data(contentsOf:place(item.id))).flatMap { MeshCode.open(Kept.self,$0) }.map { $0.mark == mark(item) } ?? false }
    private static func remember(_ parcel:MeshParcel,_ id:String,_ mark:String) {
        try? FileManager.default.createDirectory(at:shelf,withIntermediateDirectories:true)
        try? MeshCode.pack(Kept(mark:mark,parcel:parcel)).write(to:place(id),options:.atomic)
    }

    // MARK: Taking something in

    /// Whatever comes is checked as strictly as if it had been downloaded.
    static func accept(_ parcel:MeshParcel,_ urls:[URL]) throws -> [URL] {
        guard MeshLicense.free(parcel.license) else { throw MeshFault.refused }
        switch parcel.kind {
        case .model,.vision:
            let d = parcel.details
            guard urls.count == 1, let repo = d["repo"], let revision = d["revision"], let file = d["file"], let digest = d["digest"], digest == parcel.files[0].sum.hex, HubRepository.validFile(file), let architecture = d["architecture"],
                  LocalModel.supportedLicenses.contains(parcel.license.lowercased()) else { throw MeshFault.refused }
            let model = LocalModel(repo:repo,revision:revision,file:file,digest:digest,size:parcel.bytes,architecture:architecture,license:parcel.license,context:d["context"].flatMap(Int.init),parameterTotal:d["weights"].flatMap(Int64.init),origin:d["origin"]?.isEmpty == false || HubRepository.repositoryID(repo) == nil ? "starmesh" : nil)
            guard model.adapter == (parcel.kind == .vision) else { throw MeshFault.refused }
            let handle = try FileHandle(forReadingFrom:urls[0]); defer { try? handle.close() }
            guard try handle.read(upToCount:4) == Data("GGUF".utf8) else { throw LocalFailure("Not a GGUF file.") }
            try FileManager.default.createDirectory(at:LocalModel.directory,withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:model.url.path) { _ = try FileManager.default.replaceItemAt(model.url,withItemAt:urls[0]) } else { try FileManager.default.moveItem(at:urls[0],to:model.url) }
            var url = model.url, rest = URLResourceValues(); rest.isExcludedFromBackup = true; try? url.setResourceValues(rest)
            UserDefaults.standard.set(1,forKey:model.integrityKey)
            LocalModel.installed = LocalModel.installed.filter { $0.digest != digest } + [model]
            settle(parcel,"model." + digest); return [model.url]
        case .library:
            let book = try KnowledgeShelf.shared.take(urls[0],move:true)
            settle(parcel,"library." + book.id.uuidString); return [book.url]
        case .voice:
            let files = ModelFiles.shared
            guard let pack = parcel.details["pack"], packs.contains(where:{ $0.pack.rawValue == pack }), let list = files.manifest?.packs[pack], list.count == urls.count else { throw MeshFault.refused }
            // Every file has to be the one this version of the app asks for, down to the last byte.
            let pairs = try list.map { file -> (ModelManifest.File,URL) in
                guard let url = urls.first(where:{ $0.lastPathComponent == file.path.replacing("/",with:":") }), try same(url,file) else { throw MeshFault.refused }
                return (file,url)
            }
            return try pairs.map { file,url in
                let to = files.root.appending(path:file.path)
                try FileManager.default.createDirectory(at:to.deletingLastPathComponent(),withIntermediateDirectories:true)
                if FileManager.default.fileExists(atPath:to.path) { _ = try FileManager.default.replaceItemAt(to,withItemAt:url) } else { try FileManager.default.moveItem(at:url,to:to) }
                try files.confirm(file); return to
            }
        case .lora,.embedding:
            let url = try keep(urls[0],kind:parcel.kind,title:parcel.title,license:parcel.license,version:parcel.version,source:parcel.source,move:true,id:String(parcel.id.prefix(32)))
            settle(parcel,"kept." + String(parcel.id.prefix(32))); return [url]
        case .file: throw MeshFault.refused
        }
    }
    private static func settle(_ parcel:MeshParcel,_ id:String) { if let item = items().first(where:{ $0.id == id }) { remember(parcel,id,mark(item)) } }
    private static func same(_ url:URL,_ file:ModelManifest.File) throws -> Bool {
        let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
        for part in file.parts {
            var hash = MeshSum(), left = part.size
            while left > 0 { guard let data = try handle.read(upToCount:Int(min(left,1 << 20))), !data.isEmpty else { return false }; hash.add(data); left -= Int64(data.count) }
            guard hash.hex == part.sha256 else { return false }
        }
        return try handle.read(upToCount:1)?.isEmpty ?? true
    }

    // MARK: Does it run here

    enum Fit:Sendable, Equatable { case runs, tight, never, keeps }
    static func fit(_ offer:MeshOffer) -> Fit {
        guard offer.kind == .model || offer.kind == .vision else { return offer.kind == .lora || offer.kind == .embedding ? .keeps : .runs }
        let d = offer.details
        let model = LocalModel(repo:d["repo"] ?? "",revision:d["revision"] ?? "",file:d["file"] ?? "",digest:d["digest"] ?? "",size:offer.bytes,architecture:d["architecture"] ?? "",license:offer.license,context:nil,parameterTotal:d["weights"].flatMap(Int64.init))
        switch model.grade(DeviceProfile(),installed:false) { case "Incompatible": return .never; case "Limited": return .tight; default: return .runs }
    }
    enum Have:Equatable { case no, same, older(String), newer(String) }
    /// Whether this device has it, and if its version is another one.
    static func have(_ offer:MeshOffer,_ items:[MeshItem]) -> Have {
        for item in items where item.kind == offer.kind {
            if offer.kind == .model || offer.kind == .vision {
                if item.details["digest"] == offer.details["digest"] { return .same }
                if item.details["repo"] == offer.details["repo"], item.details["file"] == offer.details["file"], item.version != offer.version { return .older(item.version) }
            } else if offer.kind == .library, let name = offer.details["name"], !name.isEmpty, item.details["name"] == name {
                return item.version == offer.version ? .same : item.version < offer.version ? .older(item.version) : .newer(item.version)
            } else if item.title == offer.title, item.version == offer.version, item.bytes == offer.bytes { return .same }
        }
        return .no
    }
}
