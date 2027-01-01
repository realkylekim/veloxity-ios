import SwiftUI
import UIKit

extension MeshNames {
    /// The bubbles of Chat know a message by a UUID. The same message always gets the same one.
    static func mark(_ id:String) -> UUID { MeshCode.hash(Data(id.utf8)).withUnsafeBytes { UUID(uuid:$0.loadUnaligned(as:uuid_t.self)) } }
    static func line(_ entry:MeshEntry) -> String { entry.note.text.isEmpty ? entry.note.piece.map(piece) ?? "" : entry.note.text }
}

/// A conversation with someone near, or with a group.
final class MeshTalkController:MeshTranscript {
    private let id:String
    private let recorder = MeshRecorder()
    private var pictures:[UUID:Data] = [:]
    private var sending = false
    /// Large files that are read once before they can leave.
    private var readings:[(id:UUID,work:MeshReading)] = []
    private var chat:MeshChat { hub.chats[id] ?? MeshChat(id:id) }
    init(_ id:String,_ way:MeshWay) { self.id = id; super.init(way) }
    required init?(coder:NSCoder) { fatalError() }

    override func header() -> AnyView { AnyView(TalkBar(id:id)) }
    override func corner() -> AnyView? {
        let group = hub.chats[id]?.circle != nil
        return AnyView(RoundGlass(group ? "person.3" : "person",label:meshText("Details")) { [way,id] in way.go(group ? .group(id) : .person(id)) })
    }
    override func footer() -> AnyView { AnyView(TalkFoot(id:id)) }
    override func opening() -> AnyView { AnyView(Text(meshText("Only the devices in this chat can read it. Devices in between pass it on closed.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center).padding(.horizontal,44).padding(.vertical,16).frame(maxWidth:560)) }
    override var writable:Bool { !chat.request && !chat.gone }
    override var store:ChatAttachments? { ChatAttachments(owner:nil,folder:hub.archive.files,memory:pictures) }

    override func viewDidLoad() {
        super.viewDidLoad()
        dock.recipient = meshText("Message")
        dock.mic.accessibilityLabel = meshText("Record a voice message")
        dock.dictation.stop.isHidden = true
        dock.mic.addAction(UIAction { [weak self] _ in self?.record() },for:.touchUpInside)
        recorder.hear = { [weak self] in self?.dock.dictation.wave.hear($0) }
        dock.dictation.finish = { [weak self] how in how == .send ? self?.voice() : self?.quiet() }
        media.receiveLarge = { [weak self] url in self?.ship(url) }
    }
    override func viewWillAppear(_ animated:Bool) { super.viewWillAppear(animated); hub.open = id }
    override func viewDidDisappear(_ animated:Bool) { super.viewDidDisappear(animated); if hub.open == id { hub.open = nil }; quiet() }

    // MARK: Lines

    override func content() -> [MeshLine] {
        let chat = chat, group = chat.circle != nil, all = hub.others(chat).count
        var out:[MeshLine] = [], last:String?
        for (at,entry) in chat.entries.enumerated() {
            let mine = entry.author == nil && entry.note.dot == nil, who = entry.note.dot?.name ?? entry.name
            var turn = LocalTurn(role:mine ? "user" : "assistant",content:entry.note.text)
            turn.id = MeshNames.mark(entry.id)
            turn.at = Int64(entry.note.at.timeIntervalSince1970 * 1000)
            if let piece = entry.note.piece { turn.files = [attachment(entry,piece)] }
            if let old = entry.note.reply.flatMap({ id in chat.entries.first { $0.id == id } }) {
                turn.replyTo = QuotedReply(id:MeshNames.mark(old.id),name:name(old),text:MeshNames.line(old),local:true)
            }
            var fate:String?
            if mine {
                let next = chat.entries.dropFirst(at + 1).first { $0.author == nil && $0.note.dot == nil }
                if next.map({ self.fate($0,group,all) }) != self.fate(entry,group,all) { fate = self.fate(entry,group,all) }
            }
            let speaker = mine ? nil : group ? who : nil
            out.append(MeshLine(turn:turn,name:speaker == last ? nil : speaker,fate:fate))
            last = speaker
        }
        for one in readings {
            var turn = LocalTurn(role:"user",content:""); turn.id = one.id; turn.at = Int64(Date.now.timeIntervalSince1970 / 60) * 60_000
            turn.files = [LocalAttachment(id:one.id,name:one.work.name,mime:"application/octet-stream",size:Int(one.work.bytes))]
            out.append(MeshLine(turn:turn))
        }
        if hub.thinking.contains(id) {
            var turn = LocalTurn(role:"assistant",content:""); turn.id = MeshNames.mark("thinking"); turn.at = nil
            out.append(MeshLine(turn:turn,name:BotProfile.current.name,writing:true))
        }
        return out
    }
    private func attachment(_ entry:MeshEntry,_ piece:MeshPiece) -> LocalAttachment {
        let mark = MeshNames.mark("file " + entry.id)
        let mime = piece.kind == .photo ? (piece.name.hasSuffix(".gif") ? "image/gif" : "image/jpeg") : piece.kind == .voice ? "audio/mp4" : "application/octet-stream"
        let file = LocalAttachment(id:mark,name:piece.kind == .file ? piece.name : MeshNames.piece(piece),mime:mime,size:Int(piece.bytes))
        if file.isPhoto, pictures[mark] == nil, piece.bytes <= 8 * 1024 * 1024, let name = entry.file { pictures[mark] = try? Data(contentsOf:hub.archive.files.appending(path:name),options:.mappedIfSafe) }
        return LocalAttachment(id:mark,name:file.name,mime:mime,size:pictures[mark]?.count ?? file.size)
    }
    private func fate(_ entry:MeshEntry,_ group:Bool,_ all:Int) -> String {
        if group, !entry.delivered.isEmpty { return entry.read.isEmpty ? meshText("%1$lld of %2$lld have it",entry.delivered.count,all) : meshText("Seen by %1$lld of %2$lld",entry.read.count,all) }
        return !entry.read.isEmpty ? meshText("Seen") : !entry.delivered.isEmpty ? meshText("Delivered") : entry.late ? meshText("Did not arrive in time") : entry.state == .sent ? meshText("Sent") : meshText("Waiting for a way")
    }
    private func name(_ entry:MeshEntry) -> String { entry.note.dot?.name ?? (entry.author == nil ? hub.name : entry.name.isEmpty ? hub.title(chat) : entry.name) }
    private func entry(_ line:Int) -> MeshEntry? { lines.indices.contains(line) ? entry(lines[line].turn.id) : nil }
    private func entry(_ mark:UUID) -> MeshEntry? { chat.entries.first { MeshNames.mark($0.id) == mark } }
    private func owner(_ file:LocalAttachment) -> MeshEntry? { chat.entries.last { MeshNames.mark("file " + $0.id) == file.id } }
    private func url(_ entry:MeshEntry) -> URL? { entry.file.map { hub.archive.files.appending(path:$0) } }

    override func portrait(_ file:LocalAttachment,_ line:MeshLine) -> UIView? {
        let mine = line.turn.role == "user"
        if let one = readings.first(where:{ $0.id == file.id }) { return MeshFileBubble(reading:one.work,outgoing:true) {} }
        if let entry = owner(file), entry.note.piece?.kind == .file { return MeshFileBubble(chat:id,entry:entry.id,outgoing:mine) { [weak self] in self?.openFile(file) } }
        guard file.mime == "audio/mp4", let entry = owner(file), let piece = entry.note.piece, piece.kind == .voice else { return nil }
        let url = url(entry)
        return VoiceNote(url,name:MeshNames.piece(piece),seconds:piece.seconds,outgoing:line.turn.role == "user",state:{ url != nil && MeshPlayer.shared.now == url ? MeshPlayer.shared.part : nil },toggle:{ if let url { MeshPlayer.shared.toggle(url) } })
    }
    override func openFile(_ file:LocalAttachment) {
        guard let entry = owner(file), let piece = entry.note.piece else { return }
        if let url = url(entry) {
            if file.isPhoto, let bytes = try? Data(contentsOf:url) { presentAttachment(DraftFile(name:piece.name,mime:file.mime,bytes:bytes)) } else { preview(url) }
        } else if let parcel = piece.parcel {
            let live = hub.getting.first { $0.id == parcel.id && $0.state != .done }
            if live?.state == .checking { return }
            if live?.state == .running || live?.state == .waiting { Task { await hub.depot.pause(parcel.id) }; return }
            say(""); Task { do { try await hub.get(entry); StarMesh.shared.spareTransfer(piece.name) } catch { say(MeshState.trouble(error)) } }
        }
    }
    override func commands(_ index:Int) -> [PaletteItem] {
        guard let entry = entry(index) else { return [] }
        var items = [copyItem(lines[index].turn)].compactMap { $0 }
        if writable { items.append(PaletteItem("Quote",icon:"text.quote") { [weak self] in self?.quote(index) }) }
        if let url = url(entry) { items.append(PaletteItem("Share") { [weak self] in self?.share([url]) }) }
        if entry.file == nil, let parcel = entry.note.piece?.parcel, hub.getting.contains(where:{ $0.id == parcel.id && $0.state != .done }) { items.append(PaletteItem(meshText("Stop getting it"),icon:"xmark") { [weak self] in guard let self else { return }; Task { await self.hub.depot.cancel(parcel.id) } }) }
        if entry.author == nil, entry.delivered.isEmpty, entry.urgent != true || entry.late { items.append(PaletteItem(meshText("Make urgent"),icon:"bolt.fill") { [weak self] in guard let self else { return }; hub.hurry(entry.id,in:id) }) }
        return items
    }
    override func quote(_ index:Int) {
        guard let entry = entry(index) else { return }
        dock.replyTo = QuotedReply(id:MeshNames.mark(entry.id),name:name(entry),text:MeshNames.line(entry),local:true)
        dock.textView.becomeFirstResponder()
    }

    // MARK: Sending

    override func send() {
        let words = (dock.textView.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines), files = drafts
        guard !words.isEmpty || !files.isEmpty, !sending else { return }
        guard !files.isEmpty else { post(words,[]); return }
        sending = true
        let keys = hub.keys, me = hub.name
        Task {
            defer { sending = false }
            let pieces = await Task.detached { () -> [(MeshPiece,URL?)]? in
                var out:[(MeshPiece,URL?)] = []
                for file in files {
                    if let moving = MeshPhoto.moving(file.bytes) { out.append((MeshPiece(kind:.photo,name:"photo.gif",bytes:Int64(moving.count),data:moving),nil)); continue }
                    if file.isImage { guard let small = MeshPhoto.small(file.bytes) else { return nil }; out.append((MeshPiece(kind:.photo,name:"photo.jpg",bytes:Int64(small.count),data:small),nil)); continue }
                    let name = String(file.name.prefix(120))
                    if file.bytes.count <= MeshPiece.inside { out.append((MeshPiece(kind:.file,name:name,bytes:Int64(file.bytes.count),data:file.bytes),nil)); continue }
                    let url = FileManager.default.temporaryDirectory.appending(path:"mesh-" + UUID().uuidString)
                    guard (try? file.bytes.write(to:url)) != nil, let made = Self.parcel(url,name,Int64(file.bytes.count),keys,me) else { return nil }
                    out.append((made,url))
                }
                return out
            }.value
            guard let pieces else { say(meshText("This file could not be read.")); return }
            post(words,pieces)
            for case let url? in pieces.map(\.1) { try? FileManager.default.removeItem(at:url) }
        }
    }
    nonisolated private static func parcel(_ url:URL,_ name:String,_ size:Int64,_ keys:MeshKeys,_ me:String,_ progress:@escaping @Sendable (Double)->Void = { _ in }) -> MeshPiece? {
        guard var parcel = try? MeshParcel.make([(name,url)],kind:.file,title:name,progress:progress) else { return nil }
        parcel.sign(keys,me)
        return MeshPiece(kind:.file,name:name,bytes:size,parcel:parcel)
    }
    /// Several files are several messages. The words go with the last one.
    private func post(_ words:String,_ pieces:[(MeshPiece,URL?)]) {
        let reply = dock.replyTo.flatMap { entry($0.id)?.id }
        let shown = pieces.count == 1 ? [LocalAttachment(name:"",mime:"")] : []
        do {
            try lift(words,shown) {
                for (at,piece) in pieces.enumerated() { try hub.say(at == pieces.count - 1 ? words : "",piece:piece.0,file:piece.1,reply:at == 0 ? reply : nil,in:id) }
                if pieces.isEmpty { try hub.say(words,reply:reply,in:id) }
                return MeshNames.mark(chat.entries.last?.id ?? "")
            }
            // An answer may come when nobody is looking.
            MeshNotice.ask()
        } catch { say(meshText("It could not be sent.")) }
    }
    /// Too large for a draft. It is offered from here and fetched in pieces.
    private func ship(_ url:URL) {
        let keys = hub.keys, me = hub.name, name = String(url.lastPathComponent.prefix(120))
        let open = url.startAccessingSecurityScopedResource(), size = (try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0; if open { url.stopAccessingSecurityScopedResource() }
        let work = MeshReading(name,Int64(size)), mark = UUID()
        readings.append((mark,work)); table.anchorLatest = true; refresh()
        Task {
            defer { readings.removeAll { $0.id == mark }; refresh() }
            let piece = await Task.detached { () -> MeshPiece? in
                let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
                guard let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size > 0 else { return nil }
                return Self.parcel(url,name,Int64(size),keys,me) { part in Task { @MainActor in if part - work.part > 0.01 { work.part = part } } }
            }.value
            guard let piece else { say(meshText("This file could not be read.")); return }
            do { try hub.say("",piece:piece,file:url,in:id); TouchFeedback.shared.play(.send); table.anchorLatest = true } catch { say(meshText("It could not be sent.")) }
        }
    }

    // MARK: Voice

    private func record() {
        MeshPlayer.shared.stop()
        dock.textView.resignFirstResponder()
        Task {
            guard await recorder.begin() else { say(meshText("Allow the microphone in the Settings app.")); return }
            say(""); dock.listen(true); updateDock()
        }
    }
    private func quiet() { recorder.drop(); dock.listen(false); updateDock() }
    private func voice() {
        let taken = recorder.end()
        dock.listen(false); updateDock()
        guard let (data,seconds) = taken else { return }
        guard data.count <= MeshPiece.inside else { say(meshText("This recording is too long.")); return }
        post("",[(MeshPiece(kind:.voice,name:"voice.m4a",bytes:Int64(data.count),seconds:seconds,data:data),nil)])
    }
}

private struct TalkBar:View {
    let id:String
    @State private var hub = StarMesh.shared.hub
    @Environment(\.meshWay) private var way
    var body:some View {
        let chat = hub.chats[id] ?? MeshChat(id:id)
        MeshBar(title:hub.title(chat),detail:presence(chat))
    }
    private func presence(_ chat:MeshChat) -> String {
        if let circle = chat.circle { let here = hub.others(chat).count { hub.map.nodes[$0.address]?.steps != nil }; return meshText("%1$lld people, %2$lld here now",circle.members.count,here + 1) }
        return hub.people[id].map { hub.map.nodes[$0.address].map(MeshNames.detail) ?? meshText("Not here. Your words wait for them.") } ?? ""
    }
}
private struct TalkFoot:View {
    let id:String
    @State private var hub = StarMesh.shared.hub
    @Environment(\.meshWay) private var way
    var body:some View {
        let chat = hub.chats[id] ?? MeshChat(id:id)
        if chat.request {
            VStack(spacing:14) {
                Text(meshText("You do not know this person yet. Answer only if you want to.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center)
                HStack(spacing:10) {
                    Button { hub.trust(chat.circle?.owner ?? id,.blocked); hub.erase(id); way.back() } label:{ Text(meshText("Block")).font(.face(.body,.semibold)).foregroundStyle(.red).frame(maxWidth:.infinity,minHeight:50).background(SheetKit.plate,in:Capsule()) }
                    Button { hub.accept(id); hub.see(id) } label:{ Text(meshText("Accept")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:50).background(SheetKit.tint,in:Capsule()) }
                }.buttonStyle(.plain)
            }.padding(20).frame(maxWidth:720)
        } else if chat.gone { Text(meshText("You are no longer in this group.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(20) }
    }
}

/// The room of everyone in reach. Nothing in it is kept.
final class MeshRoomController:MeshTranscript {
    override func header() -> AnyView { AnyView(MeshBar(title:meshText("Everyone nearby"),detail:meshText("Anyone in reach can read this"))) }
    override func opening() -> AnyView { AnyView(RoomDoor()) }
    override var writable:Bool { hub.settings.room }
    override func viewDidLoad() { super.viewDidLoad(); dock.wordsOnly = true; dock.recipient = meshText("Write to everyone"); updateDock() }
    override func content() -> [MeshLine] {
        guard hub.settings.room else { return [] }
        var last:String?
        return hub.room.map { entry in
            var turn = LocalTurn(role:entry.author == nil ? "user" : "assistant",content:entry.note.text)
            turn.id = MeshNames.mark(entry.id); turn.at = Int64(entry.note.at.timeIntervalSince1970 * 1000)
            let speaker = entry.author == nil ? nil : entry.name
            defer { last = speaker }
            return MeshLine(turn:turn,name:speaker == last ? nil : speaker)
        }
    }
    override func commands(_ index:Int) -> [PaletteItem] { [copyItem(lines[index].turn)].compactMap { $0 } }
    override func quote(_ index:Int) {}
    override func send() {
        let words = (dock.textView.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        Task {
            do { try await hub.shout(words); dock.textView.text = ""; say(""); updateDock(); table.anchorLatest = true; TouchFeedback.shared.play(.send) }
            catch { say(meshText("It could not be sent.")) }
        }
    }
}
private struct RoomDoor:View {
    @State private var hub = StarMesh.shared.hub
    var body:some View {
        VStack(spacing:14) {
            Text(meshText("One room for everyone in reach")).font(.face(.title3,.semibold))
            Text(meshText("Words here are signed with your name and passed on from device to device, but they are not secret. Devices keep them for a day for people who come later.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center)
            if !hub.settings.room { Button { hub.settings.room = true } label:{ Text(meshText("Join")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).padding(.horizontal,34).frame(minHeight:50).background(SheetKit.tint,in:Capsule()) }.buttonStyle(.plain) }
        }.padding(.horizontal,34).padding(.top,120).frame(maxWidth:560)
    }
}
