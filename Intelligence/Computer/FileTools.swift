import Foundation
import ImageIO
import PDFKit

/// Files of a computer, and the way between it and the conversation.
@MainActor enum FileTools {
    private static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }

    /// Paths start from the folder this Dot is in.
    private static func path(_ input:AgentArguments,_ field:String,_ session:ComputerSession,_ agent:String) throws -> String {
        guard let path = input[field], !path.contains("\0"), path.utf8.count < 1024 else { throw AgentProblem("Give a path in \(field).") }
        if path.hasPrefix("/") || path.dropFirst().hasPrefix(":") { return path }
        if let link = session.link as? LinuxLink {
            if path == "~" || path.hasPrefix("~/") { return link.home + path.dropFirst(1) }
            return (session.folders[agent] ?? link.home) + "/" + path
        }
        if path == "~" || path.hasPrefix("~/") { return path }
        return session.folders[agent].map { $0 + "/" + path } ?? path
    }
    /// For a command line, where the home folder must not be quoted away.
    private static func quoted(_ path:String) -> String { path == "~" ? "\"$HOME\"" : path.hasPrefix("~/") ? "\"$HOME\"/" + ShellWords.quote(String(path.dropFirst(2))) : ShellWords.quote(path) }
    private static func line(_ file:ComputerFile) -> String { (file.kind == .folder ? "[folder] " : file.kind == .link ? "[link] " : "") + file.name + (file.kind == .file ? ", \(size(file.size))" : "") + ", " + AgentClock.text(file.changed) }
    static func size(_ bytes:Int64) -> String { bytes.formatted(.byteCount(style:.file)) }
    private static func scratch() -> URL { FileManager.default.temporaryDirectory.appending(path:"computer-" + UUID().uuidString) }

    // MARK: What was there before

    /// The last versions of files that were written over or deleted. They stay on this device.
    enum Versions {
        static let most:Int64 = 8 << 20
        nonisolated static func folder(_ id:UUID) -> URL { ComputerBook.folder.appending(path:"versions/" + id.uuidString,directoryHint:.isDirectory) }
        struct Version:Codable { var path:String, file:String, at:Date }
        nonisolated static func list(_ id:UUID) -> [Version] { (try? Data(contentsOf:folder(id).appending(path:"list.json"))).flatMap { try? JSONDecoder().decode([Version].self,from:$0) } ?? [] }
        static func keep(_ path:String,_ session:ComputerSession) async -> Bool {
            guard let file = try? await session.link.look(path), file.kind == .file, file.size <= most else { return false }
            let folder = folder(session.id), name = UUID().uuidString, place = folder.appending(path:name)
            try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            guard (try? await session.link.fetch(path,to:place,most:most,moved:{ _ in true })) != nil else { return false }
            var all = list(session.id) + [Version(path:path,file:name,at:Date())]
            while all.count > 60 { try? FileManager.default.removeItem(at:folder.appending(path:all.removeFirst().file)) }
            try? JSONEncoder().encode(all).write(to:folder.appending(path:"list.json"),options:.atomic)
            return true
        }
    }

    // MARK: Reading what is inside

    static func words(in file:URL,name:String) async -> String? {
        let ending = (name as NSString).pathExtension.lowercased()
        if ending == "pdf", let document = PDFDocument(url:file) { return "PDF with \(document.pageCount) pages.\n" + (document.string ?? "") }
        if ["png","jpg","jpeg","heic","gif","webp","tiff","bmp"].contains(ending), let source = CGImageSourceCreateWithURL(file as CFURL,nil), let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:2400,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) {
            let seen = await PageEyes.read(image,size:CGSize(width:image.width,height:image.height))
            return "Picture, \(image.width)x\(image.height). " + (seen.isEmpty ? "No words in it." : "Words in it:\n" + seen.map(\.text).joined(separator:"\n"))
        }
        guard let data = try? Data(contentsOf:file,options:.mappedIfSafe), !data.prefix(4096).contains(0) else { return nil }
        return String(data:data,encoding:.utf8) ?? String(data:data,encoding:.isoLatin1)
    }

    static func all(_ agent:String) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which, at = AgentTool.Field("path",.text,"the file or folder",needed:true)
        func tool(_ name:String,_ about:String,_ fields:[AgentTool.Field],_ line:String,_ effect:ShellWords.Effect,_ detail:@escaping @MainActor @Sendable (AgentArguments)->String,_ run:@escaping @MainActor @Sendable (AgentArguments,ComputerSession) async throws -> AgentOutcome) -> AgentTool {
            ComputerTools.tool(name,about,fields + [which],line) { input in
                try await work.act(agent,input["computer"],needs:.files,tool:name,line:line,effect:effect,detail:detail(input)) { session,_ in try await run(input,session) }
            }
        }
        func terminal(_ session:ComputerSession) throws { guard session.link is LinuxLink || (session.link as? ShellLink)?.unix == true else { throw AgentProblem("Use terminal_execute for this on Windows.") } }
        return [
            tool("filesystem_list","What is in a folder.",[.init("path",.text,"the folder, or nothing for the present one")],say("Looking at files"),.looks,{ $0["path"] ?? "" }) { input,session in
                let place = input["path"] == nil ? session.folders[agent] ?? ((session.link as? LinuxLink)?.home ?? ".") : try path(input,"path",session,agent), files = try await session.link.list(place)
                return ComputerTools.seen("\(place), \(files.count) items\n" + files.prefix(150).map(line).joined(separator:"\n") + (files.count > 150 ? "\n… and \(files.count - 150) more" : ""),session)
            },
            tool("filesystem_read","Read a file: text, code, a PDF, or the words in a picture.",[at,.init("from",.number,"first line, 1 unless given"),.init("lines",.number,"how many, 200 unless given")],say("Reading a file"),.looks,{ $0["path"] ?? "" }) { input,session in
                let place = try path(input,"path",session,agent), temp = scratch()
                defer { try? FileManager.default.removeItem(at:temp) }
                guard let file = try await session.link.look(place) else { throw AgentProblem("There is no file at \(place).") }
                guard file.kind != .folder else { throw AgentProblem("That is a folder. Use filesystem_list.") }
                try await session.link.fetch(place,to:temp,most:20 << 20,moved:{ _ in !Task.isCancelled })
                guard let text = await words(in:temp,name:place) else { throw AgentProblem("It is not text: \(size(file.size)). Look at it with a program in the terminal, or hand it over with filesystem_download.") }
                let lines = text.components(separatedBy:"\n"), from = max(1,Int(input.number("from") ?? 1)), piece = lines.dropFirst(from - 1).prefix(max(1,min(1000,Int(input.number("lines") ?? 200))))
                return ComputerTools.seen("\(place), \(size(file.size)), lines \(from) to \(from + max(0,piece.count - 1)) of \(lines.count)\n" + ComputerTools.cut(piece.joined(separator:"\n"),5400),session)
            },
            tool("filesystem_write","Write a text file, whole, or replace one exact passage in it. The version before is kept.",[at,.init("content",.text,"the new text",needed:true),.init("replace",.text,"an exact passage that occurs once and is replaced by content"),.init("append",.flag,"add to the end instead")],say("Writing a file"),.changes,{ ($0["path"] ?? "") + "\n" + String(($0.raw["content"] as? String ?? "").prefix(400)) }) { input,session in
                let place = try path(input,"path",session,agent), temp = scratch()
                defer { try? FileManager.default.removeItem(at:temp) }
                var text = input.raw["content"] as? String ?? ""
                let old = try await session.link.look(place)
                guard old?.kind != .folder else { throw AgentProblem("That is a folder.") }
                if input.raw["replace"] is String || input.flag("append") {
                    guard let old, old.size <= Versions.most else { throw AgentProblem("There is no such file, or it is too large to edit this way.") }
                    try await session.link.fetch(place,to:temp,most:Versions.most,moved:{ _ in true })
                    guard let had = try? String(contentsOf:temp,encoding:.utf8) else { throw AgentProblem("It is not a text file.") }
                    if input.flag("append") { text = had + text } else if let find = input.raw["replace"] as? String {
                        let count = find.isEmpty ? 0 : had.components(separatedBy:find).count - 1
                        guard count == 1 else { throw AgentProblem(count == 0 ? "That passage is not in the file. Read it again and copy the passage exactly." : "That passage occurs \(count) times. Give more of what is around it.") }
                        text = had.replacingOccurrences(of:find,with:text)
                    }
                }
                let kept = old == nil ? false : await Versions.keep(place,session)
                try Data(text.utf8).write(to:temp)
                if old == nil, session.link is LinuxLink || (session.link as? ShellLink)?.unix == true { _ = try? await ShellTools.quiet("mkdir -p \"$(dirname \(quoted(place)))\"",session,agent) }
                try await session.link.send(temp,to:place,moved:{ _ in !Task.isCancelled })
                guard let now = try await session.link.look(place), now.size == Int64(text.utf8.count) else { throw AgentProblem("The file does not have the expected size after writing.") }
                return AgentOutcome(text:"Written and checked: \(place), \(size(now.size))." + (kept ? " The version before can be brought back with filesystem_undo." : ""))
            },
            tool("filesystem_undo","Bring back a file as it was before the last change made with these tools.",[at],say("Bringing a file back"),.changes,{ $0["path"] ?? "" }) { input,session in
                let place = try path(input,"path",session,agent)
                guard let last = Versions.list(session.id).last(where:{ $0.path == place }) else { throw AgentProblem("No earlier version of \(place) was kept.") }
                try await session.link.send(Versions.folder(session.id).appending(path:last.file),to:place,moved:{ _ in true })
                return AgentOutcome(text:"\(place) is as it was at \(AgentClock.text(last.at)).")
            },
            tool("filesystem_copy","Copy a file or folder on the same computer.",[at,.init("to",.text,"the new place",needed:true)],say("Copying files"),.changes,{ ($0["path"] ?? "") + " → " + ($0["to"] ?? "") }) { input,session in
                try terminal(session)
                let from = try path(input,"path",session,agent), to = try path(input,"to",session,agent)
                _ = try await ShellTools.quiet("cp -R \(quoted(from)) \(quoted(to)) && ls -ld \(quoted(to))",session,agent,seconds:600)
                return AgentOutcome(text:"Copied to \(to).")
            },
            tool("filesystem_move","Move or rename a file or folder. Nothing is written over.",[at,.init("to",.text,"the new place",needed:true)],say("Moving files"),.changes,{ ($0["path"] ?? "") + " → " + ($0["to"] ?? "") }) { input,session in
                let from = try path(input,"path",session,agent), to = try path(input,"to",session,agent)
                if let there = try await session.link.look(to), there.kind != .folder { throw AgentProblem("There already is a file at \(to).") }
                if let link = session.link as? ShellLink, !link.unix { try await link.rename(from,to) } else { _ = try await ShellTools.quiet("mv -- \(quoted(from)) \(quoted(to))",session,agent,seconds:600) }
                return AgentOutcome(text:"Moved to \(to).")
            },
            tool("filesystem_delete","Delete a file or folder.",[at],say("Deleting files"),.destroys,{ $0["path"] ?? "" }) { input,session in
                try terminal(session)
                let place = try path(input,"path",session,agent), clean = (place as NSString).standardizingPath
                guard !["/","~","/root","/home","/home/dot","/usr","/etc","/bin","/var","/Users","/System","/Library","/Applications"].contains(clean), clean.split(separator:"/").count > 1 || place.hasPrefix("~/") else { throw AgentProblem("That folder is not deleted this way.") }
                guard let file = try await session.link.look(place) else { throw AgentProblem("There is nothing at \(place).") }
                let kept = await Versions.keep(place,session)
                _ = try await ShellTools.quiet("rm -r\(file.kind == .folder ? "" : "f") -- \(quoted(place))",session,agent,seconds:300)
                guard try await session.link.look(place) == nil else { throw AgentProblem("It is still there.") }
                return AgentOutcome(text:"Deleted: \(place)." + (kept ? " filesystem_undo can bring it back." : ""))
            },
            tool("filesystem_search","Find files by name, or by words inside.",[.init("path",.text,"where, or nothing for the present folder"),.init("name",.text,"part of a name, * allowed"),.init("contains",.text,"words inside")],say("Searching files"),.looks,{ [$0["name"],$0["contains"]].compactMap { $0 }.joined(separator:" ") }) { input,session in
                try terminal(session)
                let place = input["path"] == nil ? "." : try path(input,"path",session,agent), name = input["name"].map { $0.contains("*") ? $0 : "*" + $0 + "*" }
                guard name != nil || input["contains"] != nil else { throw AgentProblem("Give a name or words.") }
                let files = "find \(quoted(place)) \\( -name .git -o -name node_modules -o -path /proc -o -path /sys \\) -prune -o -type f" + (name.map { " -iname " + ShellWords.quote($0) } ?? "")
                let command = input["contains"].map { files + " -size -4096k -exec grep -IHn -i -F -m 3 -- " + ShellWords.quote($0) + " {} + 2>/dev/null | cut -c1-240 | head -60; true" } ?? files + " -print 2>/dev/null | head -100; true"
                let found = try await ShellTools.quiet(command,session,agent,seconds:90)
                return ComputerTools.seen(found.isEmpty ? "Nothing was found." : ComputerTools.cut(found),session)
            },
            tool("filesystem_upload","Put a file on the computer that was handed over in this app before, from any computer. Without a name it lists them.",[.init("name",.text,"the file"),.init("path",.text,"where to put it")],say("Sending a file to the computer"),.changes,{ ($0["name"] ?? "") + " → " + ($0["path"] ?? "") }) { input,session in
                let files = ((try? FileManager.default.contentsOfDirectory(at:ComputerShare.folder,includingPropertiesForKeys:[.fileSizeKey,.isRegularFileKey])) ?? []).filter { (try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true }
                guard let name = input["name"] else { return AgentOutcome(text:files.isEmpty ? "There are no files." : files.map(\.lastPathComponent).sorted().joined(separator:"\n")) }
                guard let file = files.first(where:{ $0.lastPathComponent == name }) else { throw AgentProblem("There is no file called \(name.prefix(80)). There is: " + files.prefix(30).map(\.lastPathComponent).joined(separator:", ")) }
                var place = input["path"] == nil ? (session.folders[agent].map { $0 + "/" } ?? ((session.link as? LinuxLink).map { $0.home + "/" } ?? "")) + name : try path(input,"path",session,agent)
                let there = try await session.link.look(place)
                if there?.kind == .folder { place += "/" + name } else if there != nil { _ = await Versions.keep(place,session) }
                try await session.link.send(file,to:place,moved:{ _ in !Task.isCancelled })
                return AgentOutcome(text:"\(name) is at \(place).")
            },
            tool("filesystem_download","Hand a finished file over to the person. It appears in the conversation, where they can open and share it.",[at],say("Getting a file"),.looks,{ $0["path"] ?? "" }) { input,session in
                let place = try path(input,"path",session,agent)
                guard let file = try await session.link.look(place) else { throw AgentProblem("There is no file at \(place).") }
                guard file.kind != .folder else { throw AgentProblem("Pack the folder first, for example with tar or zip.") }
                guard file.size <= 2 << 30 else { throw AgentProblem("It is too large: \(size(file.size)).") }
                let target = ComputerShare.place((place as NSString).lastPathComponent)
                do { try await session.link.fetch(place,to:target,most:file.size,moved:{ _ in !Task.isCancelled }) } catch { try? FileManager.default.removeItem(at:target); throw error }
                return AgentOutcome(text:"The person has \(target.lastPathComponent) now, \(size(file.size)).",act:card(target,file.size))
            }
        ]
    }
    /// The file in the conversation.
    static func card(_ file:URL,_ bytes:Int64) -> TurnAct {
        let ending = file.pathExtension.lowercased()
        let icon = switch ending { case "png","jpg","jpeg","heic","gif","webp": "photo"; case "csv","xlsx","xls","numbers": "tablecells"; case "zip","tar","gz","7z": "archivebox"; case "mp3","wav","m4a": "waveform"; case "mp4","mov": "film"; default: "doc" }
        return TurnAct(source:ComputerTools.source,icon:icon,title:file.lastPathComponent,lines:[.init(text:size(bytes))],link:ComputerFileLink.make(file))
    }
}

/// Points from a conversation to a file in the shared folder. Only the name is kept, because the folder moves with every update.
enum ComputerFileLink {
    static let scheme = "veloxity-file"
    static func make(_ file:URL) -> String? { var parts = URLComponents(); parts.scheme = scheme; parts.host = "computer"; parts.path = "/" + file.lastPathComponent; return parts.string }
    static func open(_ link:String) -> URL? {
        guard let parts = URLComponents(string:link), parts.scheme == scheme, parts.host == "computer" else { return nil }
        let file = ComputerShare.folder.appending(path:(parts.path as NSString).lastPathComponent)
        return FileManager.default.fileExists(atPath:file.path) ? file : nil
    }
}
