import CryptoKit
import Foundation
import ImageIO
import Synchronization

/// Foundation can skip a quote followed by a combining mark. LinuxLink also quotes paths internally.
private func checkQuotes(_ word:String) throws {
    let count = word.utf8.count(where:{ $0 == 39 })
    if count > 0, ShellWords.quote(word).utf8.count != word.utf8.count + 2 + 3 * count {
        throw AgentProblem("This name cannot be passed to the shell.")
    }
}

struct FolderLook:Equatable,Sendable {
    var hue = "", sign = "", label = ""
    static let hues = ["ember","wine","violet","indigo","blue","cyan","green","lime","amber","graphite"]
    static let signs = ["documents","download","desktop","pictures","music","videos","projects","workspace","shared","artifacts","home","templates","cloud","bookmark","star","heart","pulse","lock","letters","game"]

    private static func title(_ word:String) -> String {
        let clean = word.trimmingCharacters(in:.whitespacesAndNewlines)
        guard clean != "-" else { return "" }
        return String(String.UnicodeScalarView(clean.unicodeScalars.lazy.filter { $0.properties.generalCategory != .control }.prefix(24)))
    }
    static func read(_ hue:String,_ sign:String,_ label:String) -> Self {
        Self(hue:hues.contains(hue) ? hue : "",sign:signs.contains(sign) ? sign : "",label:title(label))
    }
    func command(_ folder:String,home:String) throws -> String {
        guard hue.isEmpty || Self.hues.contains(hue) else { throw AgentProblem("There is no such colour.") }
        guard sign.isEmpty || Self.signs.contains(sign) else { throw AgentProblem("There is no such sign.") }
        // The guest trims each argument. Keep even a final space or newline inside the path.
        var path = try LinuxLink.guestPath(folder,home:home)
        if path.last?.isWhitespace == true { path += "/." }
        let label = Self.title(label)
        try checkQuotes(label)
        return "dot-shell folder " + [path,hue,sign,label].map { ShellWords.quote($0.isEmpty ? "-" : $0) }.joined(separator:" ")
    }
}

struct FolderFace:Sendable {
    let look:FolderLook
    let icon:String
    let picture:Data?

    private struct Row:Decodable { let name:String, icon:String?, png:String?, hue:String?, sign:String?, label:String? }
    /// A small compressed picture can still ask for a very large bitmap.
    static func png(_ data:Data,side:Int) -> Bool {
        guard data.starts(with:[137,80,78,71,13,10,26,10]),
              let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...side).contains(width) && (1...side).contains(height)
    }

    /// Read as the lines arrive. LinuxLink keeps only the ends of a long answer.
    struct Reader:Sendable {
        private var line = Data(), skipping = false, left = 16 << 20
        private(set) var faces:[String:FolderFace] = [:]
        mutating func add(_ data:Data) {
            var rest = data[...]
            while !rest.isEmpty, faces.count < 200 {
                let end = rest.firstIndex(of:10) ?? rest.endIndex
                if line.count + end - rest.startIndex > 540_000 { skipping = true }
                if !skipping { line.append(rest[..<end]) }
                guard end != rest.endIndex else { return }
                if !skipping { read() }
                line.removeAll(keepingCapacity:true); skipping = false
                rest = rest[(end + 1)...]
            }
        }
        private mutating func read() {
            guard let one = try? JSONDecoder().decode(Row.self,from:line), (1...255).contains(one.name.utf8.count),
                  one.name != ".", one.name != "..", !one.name.utf8.contains(47), !one.name.utf8.contains(0) else { return }
            let look = FolderLook.read(one.hue ?? "",one.sign ?? "",one.label ?? ""), icon = one.icon ?? ""
            var picture:Data?
            if let text = one.png, text.utf8.count <= 533_336, let data = Data(base64Encoded:text),
               data.count < 400_000, data.count <= left, FolderFace.png(data,side:1024) {
                picture = data; left -= data.count
            }
            faces[one.name] = FolderFace(look:look,icon:ProgramIcons.valid(icon) ? icon : "",picture:picture)
        }
    }
}

extension LinuxLink {
    /// Make paths absolute before passing one to stat, cat or the shell. A dash can be part of a name.
    static func guestPath(_ path:String,home:String) throws -> String {
        guard !path.isEmpty, !path.utf8.contains(0) else { throw AgentProblem("A file or folder name is missing.") }
        let full = path == "~" || path.utf8.starts(with:"~/".utf8) ? home + path.dropFirst() : path.utf8.first == 47 ? path : home + "/" + path
        guard full.utf8.count < 4096 else { throw AgentProblem("The path is too long.") }
        try checkQuotes(full)
        return full
    }
    private func folders(_ command:String,input:Data? = nil,heard:@escaping @Sendable (Int,Data)->Void = { _,_ in }) async throws -> Data {
        let result = try await run(command,input:input,seconds:60,heard:heard)
        guard !result.cut, result.status == 0 else { throw AgentProblem("The folder information could not be read or changed.") }
        return result.out
    }
    func faces(in folder:String) async throws -> [String:FolderFace] {
        let reader = Mutex(FolderFace.Reader())
        _ = try await folders("dot-shell folders " + ShellWords.quote(Self.guestPath(folder,home:home))) { stream,data in
            if stream == 1 { reader.withLock { $0.add(data) } }
        }
        return reader.withLock { $0.add(Data([10])); return $0.faces }
    }
    /// Read just this folder. It may be past the first 200 siblings the desktop lists.
    func look(of folder:String) async throws -> FolderLook {
        let path = try Self.guestPath(folder,home:home), file = ShellWords.quote(path + "/.directory")
        let data = try await folders("test -d " + ShellWords.quote(path) + " && { if test -f \(file); then head -c 65536 \(file); fi; }")
        var fields:[String:String] = [:]
        for line in String(decoding:data,as:UTF8.self).split(whereSeparator:\.isNewline) {
            guard let at = line.firstIndex(of:"=") else { continue }
            fields[line[..<at].trimmingCharacters(in:.whitespaces)] = line[line.index(after:at)...].trimmingCharacters(in:.whitespacesAndNewlines)
        }
        return FolderLook.read(fields["X-Dot-Hue"] ?? "",fields["X-Dot-Sign"] ?? "",fields["X-Dot-Label"] ?? "")
    }
    func dress(_ folder:String,_ look:FolderLook) async throws {
        _ = try await folders(look.command(folder,home:home))
    }
    func give(icons:[String:Data]) async throws {
        guard !icons.isEmpty else { return }
        let place = ShellWords.quote("/home/dot/.dot/icons"), file = place + "/.manifest"
        let previous = try await folders("if test -f \(file); then head -c 524288 \(file); fi")
        guard let input = try ProgramIcons.batch(icons,previous:previous) else { return }
        _ = try await folders("mkdir -p \(place) && cd \(place) && sh -e",input:input)
    }
}

enum ProgramIcons {
    static func valid(_ id:String) -> Bool {
        (1...251).contains(id.utf8.count) && id != "." && id != ".." && id.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95].contains($0) }
    }
    /// Keep the pictures out of the argument list. Publish the manifest only after every write succeeds.
    static func batch(_ icons:[String:Data],previous:Data) throws -> Data? {
        var hashes = (try? JSONDecoder().decode([String:String].self,from:previous)) ?? [:], input = Data()
        func write(_ data:Data,_ file:String) {
            input.append(contentsOf:"tmp=$(mktemp .icon.XXXXXX)\nbase64 -d > \"$tmp\" <<'PNG'\n".utf8)
            input.append(data.base64EncodedData(options:[.lineLength76Characters,.endLineWithLineFeed]))
            input.append(contentsOf:"\nPNG\nmv -f \"$tmp\" \(ShellWords.quote("./" + file))\n".utf8)
        }
        for (id,png) in icons {
            guard valid(id), png.count <= 4 << 20, FolderFace.png(png,side:2048) else { throw AgentProblem("The program name or picture is invalid.") }
            let hash = Data(SHA256.hash(data:png)).base64EncodedString()
            if hashes[id] == hash { continue }
            write(png,id + ".png"); hashes[id] = hash
        }
        guard !input.isEmpty else { return nil }
        let manifest = try JSONEncoder().encode(hashes)
        guard manifest.count <= 524_288 else { throw AgentProblem("There are too many program pictures.") }
        write(manifest,".manifest")
        input.append(contentsOf:"pkill -HUP -x dot-shell || true\n".utf8)
        return input
    }
}

enum FolderPlace {
    /// XDG names are on disk in the language used when the desktop was set up.
    private static let places:[String:String] = {
        var all:[String:String] = [:]
        func put(_ place:String,_ names:String) {
            for name in names.split(separator:"|") { all[name.lowercased()] = place }
        }
        put("documents","Documents|文件|文档|ドキュメント|문서|Dokumente|Documentos|Documenti|Documenten|المستندات|مستندات|מסמכים")
        put("download","Downloads|Download|下載|下载|ダウンロード|다운로드|Téléchargements|Descargas|Scaricati|التنزيلات|تنزيلات|التحميلات|הורדות")
        put("desktop","Desktop|桌面|デスクトップ|바탕화면|바탕 화면|Bureau|Schreibtisch|Arbeitsfläche|Escritorio|Scrivania|Área de Trabalho|Bureaublad|سطح المكتب|שולחן העבודה|שולחן עבודה")
        put("pictures","Pictures|圖片|图片|ピクチャ|사진|그림|Images|Bilder|Imágenes|Immagini|Imagens|Afbeeldingen|الصور|صور|תמונות")
        put("music","Music|音樂|音乐|ミュージック|음악|Musique|Musik|Música|Musica|Muziek|الموسيقى|موسيقى|מוזיקה|מוסיקה")
        put("videos","Videos|影片|视频|ビデオ|비디오|동영상|Vidéos|Vídeos|Video|Video's|الفيديو|فيديو|الفيديوهات|مقاطع الفيديو|סרטוני וידאו|וידאו|סרטונים")
        put("publicshare","Public|Shared|PublicShare|公開|公共|公共的|公用|共享|공개|Öffentlich|Público|Pubblici|Pubblica|Openbaar|العام|عام|صندوق المشاركة|ציבורי")
        put("templates","Templates|範本|模板|テンプレート|서식|템플릿|Modèles|Vorlagen|Plantillas|Modelli|Modelos|Sjablonen|القوالب|قوالب|תבניות")
        put("projects","Projects"); put("workspace","Workspace"); put("artifacts","Artifacts")
        put("home","Home"); put("remote","Remote|Network|Cloud"); put("locked","Locked|Private")
        return all
    }()
    static func place(for name:String,path:String,home:String) -> String {
        let base = home.split(separator:"/"), parts = path.split(separator:"/")
        let full = parts.first == "~" ? base + parts.dropFirst() : parts
        if full == base, name == base.last.map(String.init) || name == "~" { return "home" }
        guard full == base || (full.dropLast().elementsEqual(base) && full.last == Substring(name)) else { return "folder" }
        return places[name.lowercased()] ?? "folder"
    }
}

enum FileKind {
    static func name(_ file:String) -> String {
        let name = (file as NSString).lastPathComponent.lowercased()
        if ["makefile","dockerfile","cmakelists.txt"].contains(name) { return "code" }
        switch (name as NSString).pathExtension {
        case "pdf": return "pdf"
        case "txt","text","log","nfo","ini","cfg","conf","asc": return "text"
        case "doc","docx","docm","dotx","odt","ott","rtf","rtfd","pages","md","markdown","epub","mobi": return "document"
        case "c","cc","cpp","cxx","h","hpp","hxx","m","mm","swift","rs","go","java","kt","kts","scala","cs","py","pyw","rb","lua","pl","php","js","mjs","cjs","jsx","ts","tsx","css","scss","sass","less","json","jsonl","xml","yaml","yml","toml","sql","r","dart","ex","exs","hs","asm","s","patch","diff","vue","svelte","ipynb","tex","gradle","make","mk": return "code"
        case "sh","bash","zsh","fish","ksh","csh","command","bat","cmd","ps1": return "script"
        case "png","jpg","jpeg","jpe","gif","webp","tif","tiff","heif","heic","avif","bmp","svg","svgz","ico","icns","xpm","psd","xcf","raw","dng","jxl","jp2": return "image"
        case "mp4","mov","m4v","webm","mkv","avi","mpg","mpeg","wmv","ogv","3gp","flv","m2ts": return "video"
        case "mp3","wav","wave","ogg","oga","opus","flac","m4a","m4b","aac","aif","aiff","wma","mid","midi","caf","alac": return "audio"
        case "zip","tar","tgz","gz","gzip","bz","bz2","tbz","tbz2","xz","txz","zst","zstd","tzst","7z","rar","lz","lzma","lz4","z","cab","cpio": return "archive"
        case "xls","xlsx","xlsm","xltx","ods","ots","numbers","csv","tsv": return "sheet"
        case "ppt","pptx","pptm","pps","ppsx","odp","otp","key": return "slides"
        case "ttf","ttc","otf","woff","woff2","eot","pfb": return "font"
        case "htm","html","xhtml","mhtml","webloc","url": return "web"
        case "apk","deb","rpm","pkg","msi","ipa","jar","whl","snap","flatpak": return "package"
        case "exe","app","appimage","desktop","bin","elf","so","dll","dylib","wasm","run": return "program"
        case "iso","img","dmg","vhd","vhdx","vdi","vmdk","qcow","qcow2","sqlite","sqlite3","db": return "disk"
        default: return "unknown"
        }
    }
}
