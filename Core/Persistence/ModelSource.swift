import CryptoKit
import Foundation

/// The site the catalogue and the weights come from: Hugging Face, or one that is built the same way.
enum ModelSource {
    static let home = URL(string:"https://huggingface.co")!, mirror = URL(string:"https://hf-mirror.com")!
    private static let key = "hub.source", own = "hub.source.own"
    static let changed = Notification.Name("hub.source")
    static var current:URL {
        get { UserDefaults.standard.string(forKey:key).flatMap(address) ?? home }
        set {
            UserDefaults.standard.set(newValue.absoluteString,forKey:key)
            if newValue != home, newValue != mirror { UserDefaults.standard.set(newValue.absoluteString,forKey:own) }
            NotificationCenter.default.post(name:changed,object:nil)
        }
    }
    /// The last address the person typed in.
    static var custom:URL? { UserDefaults.standard.string(forKey:own).flatMap(address) }
    /// Only the root of a site, over a protected line, and nothing the wall refuses.
    static func address(_ text:String) -> URL? {
        var text = text.trimmingCharacters(in:.whitespacesAndNewlines); if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let parts = URLComponents(string:text), let host = parts.host, host.contains(".") || host == "localhost", parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, parts.path.isEmpty,
              let url = parts.url, ["https","http"].contains(url.scheme?.lowercased() ?? ""), GuardedLine.allows(url) else { return nil }
        return url
    }
    static func name(_ url:URL) -> String { url == home ? "Hugging Face" : (url.host() ?? "") + (url.port.map { ":\($0)" } ?? "") }
    /// Pages of these sites may be pasted in place of a name.
    static func knows(_ url:URLComponents) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if ["huggingface.co","hf.co","hf-mirror.com"].contains(host) { return url.port == nil && url.scheme?.lowercased() == "https" }
        return [current,custom].contains { $0?.host()?.lowercased() == host && $0?.port == url.port && $0?.scheme == url.scheme?.lowercased() }
    }
    /// A mirror may hand a request back to Hugging Face, depending on where in the world it is asked.
    static func expected(_ answer:URL?,for asked:URL) -> Bool { answer.map { GuardedLine.allows($0) && ($0.host() == asked.host() && $0.port == asked.port || $0.host() == home.host()) } ?? false }
}

/// A model that did not come from the catalogue: a file of the person, or one that others shared.
enum ModelImport {
    enum Fault:Error, Equatable { case notModel, piece, projector, architecture(String), quant(String), auxiliary, space, incomplete }
    struct Draft:Equatable, Sendable { let title:String, file:String, size:Int64, header:ModelHeader }
    static let owner = "On this device"

    static func look(_ url:URL,name:String? = nil) throws -> Draft {
        let size = Int64((try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0), header:ModelHeader
        do { header = try ModelHeader.read(url) } catch { throw Fault.notModel }
        var file = String((name ?? url.lastPathComponent).map { "/\\%:".contains($0) || $0.isNewline ? "-" : $0 }.suffix(180))
        if !file.lowercased().hasSuffix(".gguf") { file += ".gguf" }
        if file.range(of:#"\d+-of-\d+"#,options:.regularExpression) != nil { throw Fault.piece }
        if header.projector || file.lowercased().contains("mmproj") { throw Fault.projector }
        guard LocalModel.supportedArchitectures.contains(header.architecture) else { throw Fault.architecture(header.architecture) }
        if LocalModel.quantization(file) == nil, let quant = header.quant { file = String(file.dropLast(5)) + "." + quant + ".gguf" }
        let stem = String(file.dropLast(5)).replacingOccurrences(of:#"(?i)[-_. ](?:I?Q[0-9][A-Z0-9_]*|BF16|F16|F32)$"#,with:"",options:.regularExpression)
        let named = header.name.trimmingCharacters(in:.whitespacesAndNewlines), title = named.isEmpty || named.count > 60 || named.contains("/") ? stem : named
        let draft = Draft(title:title,file:file,size:size,header:header)
        if HubRepository.auxiliary(file) { throw Fault.auxiliary }
        if draft.model("",origin:"file").issue != nil { throw Fault.quant(LocalModel.quantization(file) ?? "?") }
        return draft
    }
    /// Copies or moves the file to the other models while making its checksum, which is its name from then on.
    static func take(_ url:URL,_ draft:Draft,digest known:String? = nil,origin:String,move:Bool,progress:@escaping @Sendable (Double)->Void = { _ in }) async throws -> LocalModel {
        let model = try await Task.detached(priority:.userInitiated) { () -> LocalModel in
            let files = FileManager.default
            try files.createDirectory(at:LocalModel.directory,withIntermediateDirectories:true)
            var digest = known ?? "", place = url
            if !move {
                guard DeviceProfile().storage > draft.size + 256_000_000 else { throw Fault.space }
                place = LocalModel.directory.appending(path:"import-" + UUID().uuidString)
                files.createFile(atPath:place.path,contents:nil)
                do {
                    let from = try FileHandle(forReadingFrom:url), to = try FileHandle(forWritingTo:place); defer { try? from.close(); try? to.close() }
                    var hash = SHA256(), done:Int64 = 0
                    while let data = try autoreleasepool(invoking:{ try from.read(upToCount:4 << 20) }), !data.isEmpty { try Task.checkCancellation(); hash.update(data:data); try to.write(contentsOf:data); done += Int64(data.count); progress(Double(done) / Double(max(1,draft.size))) }
                    guard done == draft.size else { throw Fault.incomplete }
                    digest = hash.finalize().map { String(format:"%02x",$0) }.joined()
                } catch { try? files.removeItem(at:place); throw error }
            }
            let model = draft.model(digest,origin:origin)
            if files.fileExists(atPath:model.url.path) { _ = try files.replaceItemAt(model.url,withItemAt:place) } else { try files.moveItem(at:place,to:model.url) }
            var to = model.url, rest = URLResourceValues(); rest.isExcludedFromBackup = true; try? to.setResourceValues(rest)
            return model
        }.value
        return await MainActor.run {
            UserDefaults.standard.set(1,forKey:model.integrityKey)
            let had = LocalModel.installed
            // The same bytes may be here already under the name of the catalogue, which says more.
            let kept = had.first { $0.digest == model.digest } ?? model
            LocalModel.installed = had.filter { $0.digest != model.digest } + [kept]
            ModelDownloadReceipt.record(kept,installed:had); ModelTransfers.shared.notify(); return kept
        }
    }
}
extension ModelImport.Draft {
    func model(_ digest:String,origin:String) -> LocalModel {
        LocalModel(repo:ModelImport.owner + "/" + title,revision:String(digest.prefix(40)),file:file,digest:digest,size:size,architecture:header.architecture,license:header.license.isEmpty ? "unknown" : header.license,context:header.context,
                   parameterTotal:header.weights > 0 ? header.weights : nil,origin:origin)
    }
}
