import Foundation

enum GuestPlace:Hashable,Sendable {
    case folder(String), applications, trash, recent, network, computer
    static func read(_ text:String,home:String) -> Self? {
        guard !text.isEmpty, !text.utf8.contains(0) else { return nil }
        var path = text
        if !text.hasPrefix("/"), let mark = text.range(of:"://"), !text[..<mark.lowerBound].contains("/") {
            let rest = String(text[mark.upperBound...])
            switch text[..<mark.lowerBound].lowercased() {
            case "menu": return rest == "applications" || rest.hasPrefix("applications/") ? .applications : nil
            case "trash": return .trash
            case "recent": return .recent
            case "network","smb": return .network
            case "computer": return .computer
            case "file":
                guard let slash = rest.utf8.firstIndex(of:47),
                      ["","localhost"].contains(rest[..<slash].lowercased()),
                      let decoded = String(rest[slash...]).removingPercentEncoding,
                      !decoded.utf8.contains(0) else { return nil }
                path = decoded
            default: return nil
            }
        } else if text == "~" || text.utf8.starts(with:"~/".utf8) { path = home + text.dropFirst() }
        else if text.utf8.first != 47 { path = home + "/" + text }
        guard path.utf8.first == 47, !path.utf8.contains(0) else { return nil }
        var parts:[String] = []
        // Split bytes so a combining mark after a slash cannot hide a path component.
        for part in path.utf8.split(separator:47) {
            let name = String(decoding:part,as:UTF8.self)
            if name == ".." { _ = parts.popLast() }
            else if name != "." { parts.append(name) }
        }
        return .folder("/" + parts.joined(separator:"/"))
    }
    var name:String {
        switch self {
        case .folder(let path): path.utf8.split(separator:47).last.map { String(decoding:$0,as:UTF8.self) } ?? "/"
        case .applications: "Applications"
        case .trash: "Trash"
        case .recent: "Recent"
        case .network: "Network"
        case .computer: "Computer"
        }
    }
}

struct GuestProblem:LocalizedError,Sendable {
    enum Kind:String,Sendable { case denied, missing, notFolder, unsupported, offline, full, exists, other }
    let kind:Kind, detail:String, key:String
    init(_ kind:Kind,_ detail:String = "",key:String? = nil) {
        self.kind = kind; self.detail = detail
        if let key { self.key = key; return }
        self.key = switch kind {
        case .denied: "You don’t have permission to do that."
        case .missing: "The file or folder could not be found."
        case .notFolder: "This is not a folder."
        case .unsupported: "This computer doesn’t support that operation."
        case .offline: "It cannot be reached. Check the address, and that it is on and in the same network."
        case .full: "There is not enough free space on this device."
        case .exists: "There is already a file with this name."
        case .other: "The file operation failed."
        }
    }
    var text:String { key }
    var errorDescription:String? { L10n.string(key,table:.computer) + (detail.isEmpty ? "" : "\n" + detail) }
    static func from(_ error:any Error) -> Self {
        if let problem = error as? Self { return problem }
        if let fault = error as? ComputerFault {
            switch fault {
            case .timeout: return Self(.offline,key:"It did not answer in time.")
            case .reach,.lost,.refused,.stopped: return Self(.offline)
            case .auth,.trust: return Self(.denied)
            case .space: return Self(.full)
            case .unsupported: return Self(.unsupported)
            default: break
            }
        }
        return Self(.other,error.localizedDescription)
    }
}

struct GuestItem:Identifiable,Hashable,Sendable {
    enum Kind:String,Sendable { case folder, file, link, program, volume, other }
    enum Sort:Sendable { case name, size, date, kind }
    struct Trash:Hashable,Sendable {
        let original:String?, deleted:Date?, info:String
    }
    let name:String, path:String?, kind:Kind
    var size:Int64 = 0, changed:Date = .distantPast
    var target:String?, broken = false, hidden = false, readable = true
    var trash:Trash?
    /// The desktop id includes the suffix. Dot's app.open takes its stem.
    var desktopID:String?, icon:String?, summary:String?, categories:[String] = []
    var program:String? { desktopID.map { String($0.dropLast(".desktop".count)) } }
    var category:SeamProgram.Group? { kind == .program ? SeamProgram.group(categories) : nil }
    var used:Int64?, total:Int64?
    // Swift considers some different Linux names equal. Preserve their exact bytes for selection.
    var id:String { Data((path ?? desktopID ?? name).utf8).base64EncodedString() }
    var mime:String {
        switch kind {
        case .folder,.volume: return "inode/directory"
        case .program: return "application/x-desktop"
        case .link: return "inode/symlink"
        default: break
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if let type = Self.types[ext] { return type }
        return ["text","code","script"].contains(FileKind.name(name)) ? "text/plain" : "application/octet-stream"
    }
    private static let types = [
        "png":"image/png","jpeg":"image/jpeg","jpg":"image/jpeg","jpe":"image/jpeg","gif":"image/gif","tiff":"image/tiff","tif":"image/tiff",
        "webp":"image/webp","bmp":"image/bmp","heic":"image/heic","heif":"image/heif","avif":"image/avif","svg":"image/svg+xml","ico":"image/x-icon",
        "txt":"text/plain","md":"text/markdown","markdown":"text/markdown","csv":"text/csv","tsv":"text/tab-separated-values","css":"text/css",
        "html":"text/html","htm":"text/html","xml":"application/xml","json":"application/json","js":"text/javascript","sh":"text/x-shellscript",
        "pdf":"application/pdf","rtf":"application/rtf","zip":"application/zip","tar":"application/x-tar","gz":"application/gzip","tgz":"application/gzip",
        "bz2":"application/x-bzip2","xz":"application/x-xz","7z":"application/x-7z-compressed","desktop":"application/x-desktop",
        "mp3":"audio/mpeg","wav":"audio/wav","ogg":"audio/ogg","m4a":"audio/mp4","flac":"audio/flac","mp4":"video/mp4","mov":"video/quicktime",
        "webm":"video/webm","mkv":"video/x-matroska","doc":"application/msword","odt":"application/vnd.oasis.opendocument.text",
        "docx":"application/vnd.openxmlformats-officedocument.wordprocessingml.document","xlsx":"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    ]
    static func sorted(_ items:[Self],by sort:Sort = .name,ascending:Bool = true,foldersFirst:Bool = true) -> [Self] {
        func folder(_ item:Self) -> Bool { item.kind == .folder || item.kind == .volume }
        return items.sorted { a,b in
            if foldersFirst, folder(a) != folder(b) { return folder(a) }
            switch sort {
            case .size where a.size != b.size: return (a.size < b.size) == ascending
            case .date where a.changed != b.changed: return (a.changed < b.changed) == ascending
            case .kind where a.mime != b.mime: return (a.mime < b.mime) == ascending
            default:
                let order = a.name.localizedStandardCompare(b.name)
                if order == .orderedSame { return ascending ? a.id < b.id : b.id < a.id }
                return order == (ascending ? .orderedAscending : .orderedDescending)
            }
        }
    }
}
