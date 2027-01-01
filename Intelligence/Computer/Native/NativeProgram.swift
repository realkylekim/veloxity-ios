import Combine
import CoreGraphics
import Foundation

struct GuestText:Sendable {
    private(set) var text = "", revision = 0, selection = 0..<0, more = false
    private(set) var recovery:String?
    private var base = "", received = false, refreshing = false
    private var queued:[Edit] = []
    fileprivate private(set) var flight:UUID?
    var pending:Bool { !queued.isEmpty }
    fileprivate var needsSnapshot:Bool { refreshing }
    var hasRevision:Bool { received }

    init(_ text:String = "") { self.text = text; base = text }

    // String.Index at a Character boundary would round away a combining
    // mark or the boundary between carriage return and line feed.
    static func utf16(_ range:Range<Int>,in text:String) -> NSRange? {
        guard range.lowerBound >= 0, range.upperBound <= text.unicodeScalars.count else { return nil }
        let s = text.unicodeScalars
        let a = s.index(s.startIndex,offsetBy:range.lowerBound), b = s.index(a,offsetBy:range.count)
        return NSRange(location:a.utf16Offset(in:text),length:b.utf16Offset(in:text) - a.utf16Offset(in:text))
    }
    static func scalars(_ range:NSRange,in text:String) -> Range<Int>? {
        let units = text.utf16
        guard range.location >= 0, range.length >= 0, range.location <= units.count,
              range.length <= units.count - range.location else { return nil }
        let a = units.index(units.startIndex,offsetBy:range.location), b = units.index(a,offsetBy:range.length)
        let s = text.unicodeScalars
        guard let start = a.samePosition(in:s), let end = b.samePosition(in:s) else { return nil }
        return s.distance(from:s.startIndex,to:start)..<s.distance(from:s.startIndex,to:end)
    }

    fileprivate struct Edit:Sendable {
        var range:Range<Int>, put:String
        var delta:Int { put.unicodeScalars.count - range.count }
        func replacing(_ text:String) -> String {
            var s = text.unicodeScalars
            let a = s.index(s.startIndex,offsetBy:range.lowerBound), b = s.index(a,offsetBy:range.count)
            s.replaceSubrange(a..<b,with:put.unicodeScalars)
            return String(s)
        }
        func moved(_ selection:Range<Int>) -> Range<Int> {
            func offset(_ i:Int) -> Int {
                if i < range.lowerBound { return i }
                return max(range.upperBound,i) + delta
            }
            return offset(selection.lowerBound)..<offset(selection.upperBound)
        }
        mutating func shift(_ by:Int) { range = (range.lowerBound + by)..<(range.upperBound + by) }
        static func difference(_ old:String,_ new:String) -> Edit {
            let a = Array(old.unicodeScalars), b = Array(new.unicodeScalars)
            var prefix = 0, suffix = 0
            while prefix < min(a.count,b.count), a[prefix] == b[prefix] { prefix += 1 }
            while suffix < min(a.count,b.count) - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
            return Edit(range:prefix..<(a.count - suffix),put:String(String.UnicodeScalarView(b[prefix..<(b.count - suffix)])))
        }
    }

    @discardableResult mutating func edit(_ range:Range<Int>,put:String) -> Bool {
        guard range.lowerBound >= 0, range.upperBound <= text.unicodeScalars.count,
              put.utf8.count <= 1_600_000, !put.utf8.contains(0) else { return false }
        let edit = Edit(range:range,put:put)
        guard text.unicodeScalars.count + edit.delta <= 400_000 else { return false }
        let next = edit.replacing(text)
        let caret = range.lowerBound + put.unicodeScalars.count
        selection = caret..<caret
        // The guest will never echo an edit that leaves the bytes unchanged.
        if text.utf8.elementsEqual(next.utf8) { return true }
        text = next
        queued.append(edit)
        return true
    }
    fileprivate mutating func next() -> (UUID,Edit)? {
        guard !refreshing, flight == nil, let edit = queued.first else { return nil }
        let token = UUID(); flight = token
        return (token,edit)
    }
    mutating func resync() { refreshing = true; flight = nil }
    fileprivate mutating func refused() {
        recovery = text; queued = []; flight = nil
        text = base; selection = 0..<0; refreshing = false
    }
    mutating func mark(_ range:Range<Int>,local:Bool = false) {
        guard range.lowerBound >= 0, range.upperBound <= (local ? text : base).unicodeScalars.count else { return }
        selection = local ? range : queued.reduce(range) { $1.moved($0) }
    }

    // A success reply has no revision. Only the text echo advances the queue.
    @discardableResult mutating func receive(_ line:DotValue) -> Bool {
        guard let rev = line["rev"].partInt(0...9_007_199_254_740_991), let from = line["from"].partInt(),
              let to = line["to"].partInt(), from <= to, let size = line["size"].partInt(),
              let put = line["put"].partString(1_600_000), line.partFlags("more"), rev >= revision else { return false }
        let count = put.unicodeScalars.count, truncated = line["more"].isOn
        let length = truncated ? min(size,400_000) : size
        let whole = from == 0 && to == 0 && length == count
        guard count <= 400_000, !refreshing || whole, !received || rev > revision || whole else { return false }
        var remote = Edit(range:from..<to,put:put)
        if whole { remote = Edit.difference(base,put) }
        else {
            guard to <= base.unicodeScalars.count, base.unicodeScalars.count + remote.delta == length, length <= 400_000 else {
                resync(); return false
            }
        }
        let incoming = whole ? put : remote.replacing(base)
        // A provider may replace the entire buffer, even for one keystroke.
        if !whole, from == 0, to == base.unicodeScalars.count { remote = Edit.difference(base,incoming) }
        if let first = queued.first, (first.range == remote.range && first.put.utf8.elementsEqual(remote.put.utf8))
            || first.replacing(base).utf8.elementsEqual(incoming.utf8) {
            queued.removeFirst(); flight = nil
        } else if !queued.isEmpty {
            // Carry the guest change through the local coordinate spaces in
            // order. Concurrent insertions at one caret go guest first.
            var overlap = false
            for i in queued.indices {
                if remote.range.upperBound <= queued[i].range.lowerBound { queued[i].shift(remote.delta) }
                else if queued[i].range.upperBound <= remote.range.lowerBound { remote.shift(queued[i].delta) }
                else { overlap = true; break }
            }
            if overlap {
                // Do not overwrite either side of an ambiguous replacement.
                recovery = text; queued = []; flight = nil; text = incoming; selection = 0..<0
            } else {
                text = remote.replacing(text); selection = remote.moved(selection)
                if whole { flight = nil }
            }
        } else { text = incoming; selection = remote.moved(selection) }
        base = incoming; revision = rev; more = truncated; received = true; refreshing = false
        return true
    }
}

@MainActor final class NativeProgram:ObservableObject,Identifiable {
    struct Trouble:Equatable,Sendable { let id:String, text:String, time:Date }
    enum Kit:String,Sendable { case gtk3, atspi, none }
    struct ContextMenu:Sendable {
        let id:String, at:CGPoint
        var tree:PartTree
    }
    struct Rows:Sendable {
        fileprivate(set) var total = 0, items:[Int:PartRow] = [:]
        subscript(_ index:Int) -> PartRow? { items[index] }
    }
    nonisolated var id:UInt32 { win }
    let win:UInt32, pid:Int, program:String, kit:Kit
    private(set) var tree = PartTree(), texts:[String:GuestText] = [:], rows:[String:Rows] = [:]
    @Published private(set) var trouble:Trouble?
    private var detected:ProgramProfile?
    var profile:ProgramProfile {
        if let detected { return detected }
        let result = ProgramProfile.detect(tree,program:program)
        detected = result; return result
    }
    @Published private(set) var contextMenu:ContextMenu?
    let changedIDs = PassthroughSubject<Set<String>,Never>()
    private weak var link:NativeLink?
    private var wanted:[String:Range<Int>] = [:], watching:[String:Range<Int>] = [:]
    private var requestRows:Task<Void,Never>?
    private var optimistic:[String:(value:DotValue,token:UUID,timer:Task<Void,Never>)] = [:]
    private var refresh:[String:Task<Void,Never>] = [:], marks:Set<String> = [], retried:Set<String> = []
    private struct Request:Hashable { let id:String, action:String, row:String }
    private var pending:[Request:UUID] = [:], presses:[String:ContinuousClock.Instant] = [:]
    private var focusTask:Task<Void,Never>?, wantedFocus:String?, focusing:String?
    private var listening = true
    private var window:DotValue { .number(Double(win)) }

    init(win:UInt32,pid:Int,program:String,kit:Kit,link:NativeLink) {
        self.win = win; self.pid = pid; self.program = program; self.kit = kit; self.link = link
    }

    func open() { listening = true; request(["do":"open","win":window]) }
    func leave() {
        link?.tell(["do":"leave","win":window]); listening = false
        let ids = Set(tree.nodes.keys).union(contextMenu?.tree.nodes.keys.map { $0 } ?? [])
        tree = PartTree(); detected = nil; contextMenu = nil; clear(ids); cancelRequests()
        link?.index(ids,of:self); changedIDs.send(ids)
    }
    func detach() {
        link = nil; listening = false; cancelRequests()
        for value in optimistic.values { value.timer.cancel() }
        for task in refresh.values { task.cancel() }
        optimistic = [:]; refresh = [:]
    }
    private func cancelRequests() {
        requestRows?.cancel(); requestRows = nil; focusTask?.cancel(); focusTask = nil
        wantedFocus = nil; focusing = nil; pending = [:]; presses = [:]
    }
    private func clear(_ ids:Set<String>) {
        guard !ids.isEmpty else { return }
        pending = pending.filter { !ids.contains($0.key.id) }
        if let wantedFocus, ids.contains(wantedFocus) { self.wantedFocus = nil }
        if let focusing, ids.contains(focusing) { self.focusing = nil }
        for id in ids {
            presses[id] = nil; rows[id] = nil; texts[id] = nil; wanted[id] = nil; watching[id] = nil
            optimistic.removeValue(forKey:id)?.timer.cancel()
            refresh.removeValue(forKey:id)?.cancel(); marks.remove(id); retried.remove(id)
        }
    }
    func receive(_ line:DotValue) {
        guard listening else { return }
        let id = line["id"].string
        switch line["t"].string {
        case "put":
            let change = tree.apply(line)
            guard change.accepted else { return }
            if !change.ids.isEmpty { detected = nil }
            if change.structure { objectWillChange.send() }
            link?.index(change.ids,of:self)
            clear(change.ids.filter { tree[$0] == nil })
            var changed = change.ids
            for raw in line["nodes"].items {
                let key = raw["id"].string
                guard let node = tree[key] else { continue }
                if let local = optimistic[key], node.v == local.value {
                    optimistic.removeValue(forKey:key)?.timer.cancel(); changed.insert(key)
                }
                if !node.secret && (node.kind == .text || node.kind == .entry || node.kind == .search) {
                    // Entries also appear in put. Its text is already the result
                    // of the delta that follows, so only use it to seed a buffer.
                    if texts[key] == nil || (texts[key]?.hasRevision == false && texts[key]?.pending == false) {
                        texts[key] = GuestText(node.text)
                    }
                } else { texts[key] = nil }
                if !node.kind.isList {
                    rows[key] = nil; watching[key] = nil; wanted[key] = nil
                } else if let total = node.total, rows[key]?.total != total {
                    rows[key] = Rows(total:total); watching[key] = nil
                }
            }
            if !changed.isEmpty { changedIDs.send(changed) }
        case "menu":
            guard line["id"].partID != nil else { return }
            var ids = Set(contextMenu?.tree.nodes.keys.map { $0 } ?? [])
            if line["gone"].isOn {
                guard contextMenu?.id == id else { return }
                contextMenu = nil
            } else {
                guard let at = line["at"].partArray(2,{ $0.partNumber }), at.count == 2,
                      at.allSatisfy({ abs($0) <= 16_777_216 }) else { return }
                var menu = PartTree()
                guard menu.apply(line).accepted else { return }
                contextMenu = ContextMenu(id:id,at:CGPoint(x:at[0],y:at[1]),tree:menu)
                ids.formUnion(menu.nodes.keys)
            }
            clear(ids.filter { tree[$0] == nil && contextMenu?.tree[$0] == nil })
            link?.index(ids,of:self); changedIDs.send(ids)
        case "rows":
            guard tree[id]?.kind.isList == true, let start = line["from"].partInt(), let total = line["total"].partInt(),
                  let page = line["rows"].partArray(512,PartRow.init), start <= total, page.count <= total - start else { return }
            var list = rows[id] ?? Rows()
            if list.total != total { list = Rows(total:total) }
            let keep = watching[id] ?? start..<(start + page.count)
            list.items = list.items.filter { keep.contains($0.key) }
            for (offset,row) in page.enumerated() where keep.contains(start + offset) { list.items[start + offset] = row }
            rows[id] = list; changedIDs.send([id])
        case "text":
            guard texts[id] != nil else { return }
            let token = texts[id]?.flight
            if texts[id]?.receive(line) == true {
                if texts[id]?.flight == nil { refresh.removeValue(forKey:id)?.cancel() }
                if texts[id]?.pending == false || (token != nil && texts[id]?.flight == nil) { retried.remove(id) }
                changedIDs.send([id]); flush(id)
            } else if texts[id]?.needsSnapshot == true { requestSnapshot(id) }
        case "mark":
            guard let a = line["from"].partInt(), let b = line["to"].partInt(), a <= b, texts[id] != nil, !marks.contains(id) else { return }
            texts[id]?.mark(a..<b); changedIDs.send([id])
        default: break
        }
    }

    func need(rows range:Range<Int>,of id:String) {
        guard tree[id]?.kind.isList == true, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= 2_147_483_647 else { return }
        var next = range.lowerBound..<min(range.upperBound,range.lowerBound + 512)
        if let old = wanted[id] {
            let both = min(old.lowerBound,next.lowerBound)..<max(old.upperBound,next.upperBound)
            if both.count <= 512 { next = both }
        }
        wanted[id] = next
        guard requestRows == nil else { return }
        requestRows = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
            self?.watch()
        }
    }
    private func watch() {
        requestRows = nil
        let ranges = wanted; wanted = [:]
        for (id,range) in ranges where watching[id] != range {
            watching[id] = range
            request(["do":"rows","id":.text(id),"from":.number(Double(range.lowerBound)),"count":.number(Double(range.count))])
        }
    }

    func value(_ id:String) -> DotValue { optimistic[id]?.value ?? tree[id]?.v ?? .none }
    func set(_ id:String,_ value:DotValue) {
        guard let node = tree[id], !node.off, node.edit else { fail(id,ComputerFault.refused); return }
        guard let link else { fail(id,ComputerFault.lost); return }
        switch value {
        case .number(let n) where n.isFinite: break
        case .flag: break
        case .text where value.partString(1_600_000) != nil: break
        case .list where node.kind == .file && value.partArray(512,{ $0.partString(16_384) }) != nil: break
        default: fail(id,ComputerFault.unsupported); return
        }
        let token = UUID()
        optimistic[id]?.timer.cancel()
        let timer = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(1500)) } catch { return }
            self?.rollback(id,token,ComputerFault.timeout)
        }
        optimistic[id] = (value,token,timer); changedIDs.send([id])
        link.tell(["do":"value","id":.text(id),"v":value]) { [weak self] result in
            guard let self, optimistic[id]?.token == token else { return }
            if case .failure(let error) = result { rollback(id,token,error) }
            else if tree[id]?.v == value { optimistic.removeValue(forKey:id)?.timer.cancel() }
        }
    }
    private func rollback(_ id:String,_ token:UUID,_ error:Error) {
        guard optimistic[id]?.token == token else { return }
        optimistic.removeValue(forKey:id)?.timer.cancel(); fail(id,error); changedIDs.send([id])
    }

    func edit(_ id:String,from:Int,to:Int,put:String) {
        guard link != nil, listening else { fail(id,ComputerFault.lost); return }
        guard from <= to, tree[id]?.edit == true, tree[id]?.off == false, texts[id]?.edit(from..<to,put:put) == true else {
            fail(id,ComputerFault.refused); return
        }
        changedIDs.send([id]); flush(id)
    }
    private func flush(_ id:String) {
        guard let rev = texts[id]?.revision else { return }
        if let (token,edit) = texts[id]?.next() {
            link?.tell(["do":"text","id":.text(id),"rev":.number(Double(rev)),"from":.number(Double(edit.range.lowerBound)),
                        "to":.number(Double(edit.range.upperBound)),"put":.text(edit.put)]) { [weak self] result in
                guard let self, texts[id]?.flight == token else { return }
                switch result {
                case .failure(let error):
                    if let guest = error as? AgentProblem, guest.text.hasPrefix("The text changed."), retry(id) {
                        requestSnapshot(id)
                    } else { refuseText(id,error) }
                case .success:
                    // Some controls filter input without emitting a change.
                    // A reply alone cannot tell us which bytes they accepted.
                    refresh[id]?.cancel()
                    refresh[id] = Task { [weak self] in
                        do { try await Task.sleep(for:.seconds(1)) } catch { return }
                        guard let self, texts[id]?.flight == token else { return }
                        refresh[id] = nil
                        if retry(id) { reopen(id) } else { refuseText(id,ComputerFault.timeout) }
                    }
                }
            }
        } else if texts[id]?.pending == false, marks.remove(id) != nil, let range = texts[id]?.selection { select(id,range) }
    }
    private func retry(_ id:String) -> Bool {
        // A permanently read-only range would reopen the window forever.
        // Keep the draft available after the first unsuccessful retry.
        if retried.insert(id).inserted { texts[id]?.resync(); return true }
        return false
    }
    private func refuseText(_ id:String,_ error:Error) {
        texts[id]?.refused(); retried.remove(id); marks.remove(id); fail(id,error); changedIDs.send([id])
    }
    private func reopen(_ id:String) {
        open()
        refresh[id] = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(10)) } catch { return }
            guard let self, texts[id]?.needsSnapshot == true else { return }
            refresh[id] = nil; refuseText(id,ComputerFault.timeout)
        }
    }
    private func requestSnapshot(_ id:String) {
        // A stale revision normally brings the snapshot in the same batch.
        // Open again only if it never arrives. There is no separate read command.
        guard refresh[id] == nil else { return }
        refresh[id] = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            guard let self, texts[id]?.needsSnapshot == true else { return }
            refresh[id] = nil; reopen(id)
        }
    }
    func select(_ id:String,_ range:Range<Int>) {
        guard let state = texts[id], range.lowerBound >= 0, range.upperBound <= state.text.unicodeScalars.count else { return }
        texts[id]?.mark(range,local:true); changedIDs.send([id])
        if state.pending { marks.insert(id); return }
        request(["do":"mark","id":.text(id),"from":.number(Double(range.lowerBound)),"to":.number(Double(range.upperBound))])
    }

    private func fail(_ id:String,_ error:Error) {
        let text:String
        if let guest = error as? AgentProblem, !guest.text.isEmpty { text = guest.text }
        else if error as? ComputerFault == .timeout { text = "It did not answer in time." }
        else if error as? ComputerFault == .lost { text = "The connection broke off." }
        else { text = "The program could not do that." }
        trouble = Trouble(id:id,text:L10n.string(text,table:.computer),time:.now)
    }
    // A late answer cannot release a newer press or undo a newer selection.
    private func request(_ fields:[String:DotValue]) {
        let id = fields["id"]?.string ?? String(win), operation = fields["do"]?.string ?? ""
        guard let link, listening || operation == "bare" else { fail(id,ComputerFault.lost); return }
        let key = Request(id:id,action:fields["act"]?.string ?? operation,row:fields["key"]?.string ?? "")
        let token = UUID()
        pending[key] = token
        link.tell(fields) { [weak self] result in
            guard let self, pending[key] == token else { return }
            pending[key] = nil
            if operation == "press" { presses[id] = nil }
            if operation == "focus" { focusing = nil }
            if case .failure(let error) = result {
                if operation == "rows" { watching[id] = nil }
                fail(id,error)
            }
        }
    }
    func press(_ id:String,again:Bool = false) {
        let node = contextMenu?.tree[id] ?? tree[id]
        guard link != nil, listening else { fail(id,ComputerFault.lost); return }
        guard node?.off != true else { fail(id,ComputerFault.refused); return }
        let repeatable = again || node?.kind == .spin || ([.button,.toggle].contains(node?.kind) && profile.style == .keypad)
        let now = ContinuousClock.now
        if !repeatable, let last = presses[id], last.duration(to:now) < .milliseconds(350) { return }
        presses[id] = now
        request(["do":"press","id":.text(id)])
    }
    func focus(_ id:String) {
        guard link != nil, listening else { fail(id,ComputerFault.lost); return }
        if let focusing, focusing != id {
            pending[Request(id:focusing,action:"focus",row:"")] = nil; self.focusing = nil
        }
        wantedFocus = id
        guard focusTask == nil else { return }
        focusTask = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
            guard let self else { return }
            focusTask = nil
            guard let target = wantedFocus else { return }
            wantedFocus = nil
            guard focusing != target else { return }
            focusing = target
            request(["do":"focus","id":.text(target)])
        }
    }
    func pick(_ id:String,_ index:Int) {
        guard (0..<6000).contains(index) else { fail(id,ComputerFault.unsupported); return }
        guard let link, listening, !link.isOver else { fail(id,ComputerFault.lost); return }
        // The bridge uses the reply number as the option index, so it cannot correlate a reply.
        link.tell(["do":"pick","id":.text(id),"n":.number(Double(index))])
    }
    private func row(_ id:String,_ key:String,_ action:String,column:Int? = nil,value:DotValue? = nil) {
        var fields:[String:DotValue] = ["do":"row","id":.text(id),"key":.text(key),"act":.text(action)]
        if let column { fields["column"] = .number(Double(column)) }
        fields["v"] = value; request(fields)
    }
    func select(_ id:String,key:String,add:Bool = false) { row(id,key,add ? "add" : "select") }
    func open(_ id:String,key:String) { row(id,key,"open") }
    func expand(_ id:String,key:String,on:Bool = true) { row(id,key,on ? "expand" : "fold") }
    func check(_ id:String,key:String,column:Int? = nil) { row(id,key,"check",column:column) }
    /// Presses the head of a column. The program sorts, and says afterwards by what.
    func sort(_ id:String,column:Int) { row(id,"","sort",column:column) }
    func edit(_ id:String,key:String,column:Int,put:String) { row(id,key,"edit",column:column,value:.text(put)) }
    func menu(_ id:String,key:String? = nil) {
        if let key { row(id,key,"menu") } else { request(["do":"menu","id":.text(id)]) }
    }
    func fill(_ id:String) { request(["do":"fill","win":window,"id":.text(id)]) }
    func closeMenu(_ id:String? = nil) {
        if let key = id ?? contextMenu?.id { request(["do":"close","id":.text(key)]) }
    }
    func bare(_ on:Bool,kinds:[String] = ["menubar","toolbar","statusbar"]) {
        request(["do":"bare","win":window,"on":.flag(on),"kinds":.list(kinds.map(DotValue.text))])
    }
}
