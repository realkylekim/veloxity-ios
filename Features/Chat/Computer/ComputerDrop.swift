import UIKit
import UniformTypeIdentifiers

/// Files on their way within the app. Only the computer they lie on can take them by their path.
struct GuestDrag { let computer:UUID, paths:[String] }

/// Things that are let go over a computer: files from other apps, photos, or something from another computer. They land in its
/// Downloads, and over a window they also arrive in that program, as if they came from another one beside it. Words are put
/// where the cursor is.
extension ComputerPanel:UIDropInteractionDelegate {
    func dropInteraction(_ interaction:UIDropInteraction,canHandle drop:any UIDropSession) -> Bool { session != nil && level == .full && phase == .person }
    func dropInteraction(_ interaction:UIDropInteraction,sessionDidUpdate drop:any UIDropSession) -> UIDropProposal {
        if seamed { field.hovers(drop.location(in:field)) }
        if let drag = drop.localDragSession?.localContext as? GuestDrag, drag.computer == session?.id { return UIDropProposal(operation:!seamed || field.window(at:drop.location(in:field)) != nil ? .copy : .cancel) }
        let words = drop.items.allSatisfy { Self.file($0.itemProvider) == nil } && drop.canLoadObjects(ofClass:NSString.self)
        return UIDropProposal(operation:words ? (ClipWay.chosen.sends && session?.screen != nil ? .copy : .forbidden) : session?.link.abilities.contains(.files) == true ? .copy : .forbidden)
    }
    func dropInteraction(_ interaction:UIDropInteraction,sessionDidExit drop:any UIDropSession) { field.hovers(nil) }
    func dropInteraction(_ interaction:UIDropInteraction,sessionDidEnd drop:any UIDropSession) { field.hovers(nil) }
    func dropInteraction(_ interaction:UIDropInteraction,performDrop drop:any UIDropSession) {
        guard let session else { return }
        field.hovers(nil)
        let point = drop.location(in:field), over = seamed ? field.window(at:point) : nil, there = over == nil ? nil : field.there(point)
        if let over { field.show(over.id) }
        // What already lies on this computer is handed over as it is. Nothing is copied on the way.
        if let drag = drop.localDragSession?.localContext as? GuestDrag, drag.computer == session.id {
            // At a prompt a file is its name, as in every terminal.
            if let over, ProgramKnowledge.role(over.info.program) == .terminal, let screen = session.screen { TouchFeedback.shared.play(.settle); later(0.3) { [weak self] in self?.paste(drag.paths.map(ShellWords.quote).joined(separator:" ") + " ",screen) } }
            else if let over, let there { TouchFeedback.shared.play(.settle); session.seam?.act("drop",over.id,["x":.number(there.x.rounded()),"y":.number(there.y.rounded()),"files":.list(drag.paths.map(DotValue.text))]) }
            return
        }
        let files = drop.items.map(\.itemProvider).filter { Self.file($0) != nil }
        if files.isEmpty, let screen = session.screen {
            _ = drop.loadObjects(ofClass:NSString.self) { [weak self] found in
                let text = found.compactMap { $0 as? String }.joined(separator:"\n"); guard !text.isEmpty else { return }
                self?.paste(text,screen)
            }
            return
        }
        // What is asked for later than this is no longer handed out.
        let kept = files.map { one in Task { try await Self.keep(one) } }
        Task { [weak self] in
            let paths = await self?.bring(kept,to:session) ?? []
            guard !paths.isEmpty, let over, let there else { return }
            if ProgramKnowledge.role(over.info.program) == .terminal, let screen = session.screen { self?.paste(paths.map(ShellWords.quote).joined(separator:" ") + " ",screen); return }
            session.seam?.act("drop",over.id,["x":.number(there.x.rounded()),"y":.number(there.y.rounded()),"files":.list(paths.map(DotValue.text))])
        }
    }
    /// Puts words where the cursor is. They go by the clipboard of the computer, and what this device has copied stays out of it.
    func paste(_ text:String,_ screen:any ComputerScreen) {
        screen.copy(text)
        let shell = seamed && field.windows[field.front].map { ProgramKnowledge.role($0.info.program) == .terminal } ?? false
        later {
            let keys = ScreenKey.combination(shell ? "ctrl+shift+v" : "ctrl+v") ?? []
            for one in keys { screen.key(one,down:true) }; for one in keys.reversed() { screen.key(one,down:false) }
        }
    }
    /// The kind under which a dragged thing is a file. Plain words have none.
    private static func file(_ one:NSItemProvider) -> String? {
        let kinds = one.registeredTypeIdentifiers.compactMap(UTType.init)
        if let folder = kinds.first(where:{ $0.conforms(to:.folder) }) { return folder.identifier }
        if one.suggestedName == nil, kinds.contains(where:{ $0.conforms(to:.text) || $0.conforms(to:.url) }) { return nil }
        return kinds.first { $0.conforms(to:.data) && !$0.conforms(to:.url) }?.identifier
    }
    /// The file belongs to the other app and is gone once this returns, so a copy is made.
    private static func keep(_ one:NSItemProvider) async throws -> URL {
        guard let kind = file(one) else { throw ComputerFault.other }
        return try await withCheckedThrowingContinuation { done in
            _ = one.loadFileRepresentation(forTypeIdentifier:kind) { url,error in
                guard let url else { done.resume(throwing:error ?? ComputerFault.other); return }
                let home = FileManager.default.temporaryDirectory.appending(path:"drop-" + UUID().uuidString,directoryHint:.isDirectory), to = home.appending(path:url.lastPathComponent)
                do { try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true); try FileManager.default.copyItem(at:url,to:to); done.resume(returning:to) } catch { done.resume(throwing:error) }
            }
        }
    }
    private func bring(_ files:[Task<URL,Error>],to session:ComputerSession) async -> [String] {
        let home = (session.link as? LinuxLink)?.home ?? "~", folder = ((try? await session.link.list(home)) ?? []).contains { $0.name == "Downloads" && $0.kind == .folder } ? home + "/Downloads" : home
        var taken = Set(((try? await session.link.list(folder)) ?? []).map(\.name)), paths:[String] = []
        for one in files {
            do {
                let file = try await one.value; defer { try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) }
                var folderToo:ObjCBool = false
                if FileManager.default.fileExists(atPath:file.path,isDirectory:&folderToo), folderToo.boolValue { news.show(say("Folders cannot be sent yet. Drop the files in it instead."),stays:false); continue }
                let name = Self.free(file.lastPathComponent,taken); taken.insert(name)
                news.show(name,stays:true)
                try await session.link.send(file,to:folder + "/" + name) { [weak self] share in Task { @MainActor in self?.news.show("\(name)  \(L10n.percent(share))",stays:true) }; return true }
                paths.append(folder + "/" + name)
            } catch { news.show(ComputerText.fault(error),stays:false); return paths }
        }
        if !paths.isEmpty { TouchFeedback.shared.play(.success); later(0.2) { [weak self] in self?.news.show(self?.say("Put into Downloads") ?? "",stays:false) } }
        return paths
    }
    /// Nothing there is written over.
    nonisolated static func free(_ name:String,_ taken:Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let base = (name as NSString).deletingPathExtension, end = (name as NSString).pathExtension
        var n = 2; while taken.contains("\(base) \(n)" + (end.isEmpty ? "" : "." + end)) { n += 1 }
        return "\(base) \(n)" + (end.isEmpty ? "" : "." + end)
    }
}

/// A file on a computer that can be dragged away. It is only fetched once somebody lets it go somewhere.
enum ComputerDrag {
    @MainActor static func item(_ path:String,_ session:ComputerSession) -> NSItemProvider {
        let name = (path as NSString).lastPathComponent, kind = UTType(filenameExtension:(name as NSString).pathExtension) ?? .data, link = session.link
        let one = NSItemProvider(); one.suggestedName = name
        one.registerFileRepresentation(forTypeIdentifier:kind.identifier,fileOptions:[],visibility:.all) { done in
            let whole = Progress(totalUnitCount:1000)
            let task = Task {
                do {
                    let home = FileManager.default.temporaryDirectory.appending(path:"drag-" + UUID().uuidString,directoryHint:.isDirectory), to = home.appending(path:name)
                    try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
                    try await link.fetch(path,to:to,most:2 << 30) { share in whole.completedUnitCount = Int64(share * 1000); return !whole.isCancelled }
                    done(to,false,nil)
                } catch { done(nil,false,error) }
            }
            whole.cancellationHandler = { task.cancel() }
            return whole
        }
        return one
    }
}
