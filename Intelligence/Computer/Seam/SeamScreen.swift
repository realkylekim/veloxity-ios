import CoreGraphics
import Foundation

/// How the programs of a computer are shown: on its whole desktop, or each window by itself.
enum ComputerShape:String,Codable,CaseIterable,Sendable { case desktop, apps }

/// One window as the computer describes it. Places are in its pixels.
struct SeamInfo:Equatable,Sendable {
    let id:UInt32
    var frame = CGRect.zero
    /// A menu, a hint or a list: it belongs to a program, but nobody can move it.
    var pops = false, hint = false
    /// The window it belongs to, as a dialog does.
    var over:UInt32 = 0
    var title = "", program = "", dialog = false, splash = false, bare = false, large = false, full = false, clear = false, hidden = false
    var least = CGSize.zero, most = CGSize.zero
    /// It has one size and nothing else.
    var fixed:Bool { most.width > 0 && most == least }

    init(id:UInt32) { self.id = id }
    mutating func read(_ value:DotValue) {
        func size(_ key:String) -> CGSize { let two = value[key].items; return two.count == 2 ? CGSize(width:two[0].double,height:two[1].double) : .zero }
        place(value)
        pops = value["pop"].isOn; hint = value["hint"].isOn; clear = value["alpha"].isOn; over = UInt32(clamping:value["over"].int); hidden = false
        title = value["title"].string; program = value["class"].string; dialog = value["dialog"].isOn; splash = value["splash"].isOn; bare = value["bare"].isOn; large = value["large"].isOn; full = value["full"].isOn
        least = size("least"); most = size("most")
    }
    mutating func place(_ value:DotValue) { frame = CGRect(x:value["x"].double,y:value["y"].double,width:max(1,value["w"].double),height:max(1,value["h"].double)) }
}

/// The pixels of one window. They are written by whoever receives them. The graphics chip reads them in the same place, and
/// while it does nobody writes, so no picture is ever half old and half new.
final class SeamPicture:@unchecked Sendable {
    let width:Int, height:Int
    var stride:Int { width * 4 }
    /// Whole pages, as the chip needs them.
    let pixels:UnsafeMutableRawPointer, room:Int
    private let line = NSCondition()
    private var readers = 0
    init(_ width:Int,_ height:Int) {
        self.width = width; self.height = height
        let page = Int(getpagesize())
        room = (max(1,width * height * 4) + page - 1) / page * page
        // Fresh pages are zero and cost nothing until something is written.
        let made = mmap(nil,room,PROT_READ | PROT_WRITE,MAP_PRIVATE | MAP_ANON,-1,0)
        guard let made, made != MAP_FAILED else { fatalError("No memory for a window of \(width) by \(height)") }
        pixels = made
    }
    deinit { munmap(pixels,room) }
    /// Takes over a part and says where it really is different. Programs often redraw what was there already.
    func take(_ from:UnsafeRawPointer,x:Int,y:Int,width w:Int,height h:Int,stride:Int? = nil) -> CGRect {
        guard x >= 0, y >= 0, w > 0, h > 0, x + w <= width, y + h <= height else { return .null }
        line.lock(); defer { line.unlock() }
        var first = -1, last = -1, left = w, right = 0
        for row in 0..<h {
            let to = pixels + ((y + row) * width + x) * 4, source = from + row * (stride ?? w * 4)
            guard memcmp(to,source,w * 4) != 0 else { continue }
            if first < 0 { first = row; while readers > 0 { line.wait() } }
            last = row
            let old = to.assumingMemoryBound(to:UInt32.self)
            func new(_ at:Int) -> UInt32 { source.loadUnaligned(fromByteOffset:at * 4,as:UInt32.self) }
            var a = 0; while a < left, old[a] == new(a) { a += 1 }
            var b = w; while b > right, old[b - 1] == new(b - 1) { b -= 1 }
            left = min(left,a); right = max(right,b)
            memcpy(to,source,w * 4)
        }
        return first < 0 ? .null : CGRect(x:x + left,y:y + first,width:right - left,height:last - first + 1)
    }
    func read<T>(_ body:(UnsafeRawPointer)->T) -> T { line.lock(); defer { line.unlock() }; return body(UnsafeRawPointer(pixels)) }
    /// From here until it is given back the chip may read it.
    func lend() { line.lock(); readers += 1; line.unlock() }
    func giveBack() { line.lock(); readers -= 1; if readers == 0 { line.broadcast() }; line.unlock() }
}

/// The screen of a computer whose windows arrive one by one. Whoever works on it, a hand or a Dot, still gives places on the
/// whole of it, and hands and keys go the same way as before. Only the picture is put together here.
final class SeamScreen:ComputerScreen,@unchecked Sendable {
    enum Event:Sendable { case window(SeamInfo), moved(UInt32,CGRect), hidden(UInt32), gone(UInt32), active(UInt32), sized(CGSize), icon(UInt32,Data), drew(UInt32,CGRect), dropped(Bool), refused(String,Bool), shifted, ended }
    let base:any ComputerScreen
    let news = ScreenNews()
    private let line = NSLock()
    private var infos:[UInt32:SeamInfo] = [:], pictures:[UInt32:SeamPicture] = [:], order:[UInt32] = [], icons:[UInt32:Data] = [:], front:UInt32 = 0, over = false
    /// Everybody who shows windows of it, one for each window of this app. What one shows no other does, and new ones go to
    /// whoever was used last.
    private var ears:[(id:UUID,hear:@Sendable (Event)->Void)] = [], owners:[UInt32:UUID] = [:], lead:UUID?, rooms:[UUID:CGSize] = [:], sights:[UUID:Set<UInt32>] = [:]
    /// Those who show one program only. They never get the windows somebody else leaves behind.
    private var loners:Set<UUID> = []
    /// How the other side is told something, and how it is given another size.
    private let tell:@Sendable (DotValue)->Void, size_:@Sendable (Int,Int)->Void, leave:@Sendable ()->Void
    private var seen:Set<UInt32>?, speed = 16

    init(_ base:any ComputerScreen,tell:@escaping @Sendable (DotValue)->Void,size:@escaping @Sendable (Int,Int)->Void,leave:@escaping @Sendable ()->Void) {
        self.base = base; self.tell = tell; size_ = size; self.leave = leave
        base.pace(0)
        base.news.hear(id) { [weak self] event in
            switch event {
            case .ended(let fault,let why): self?.news.tell(.ended(fault,why))
            case .copied: self?.news.tell(event)
            case .pointer: self?.news.point(self?.base.news.pointer)
            default: break
            }
        }
    }
    deinit { close() }
    private var closed = false
    /// Gives the windows back to their desktop.
    func close() { guard line.withLock({ defer { closed = true }; return !closed }) else { return }; base.news.hear(id,nil); leave() }
    private let id = UUID()

    // MARK: What comes in

    /// Everything known so far, for a listener that comes later. Whoever goes leaves its windows to the others. When only
    /// programs with a window of their own are left, the rest waits until somebody shows everything again.
    func hear(_ who:UUID,alone:Bool = false,_ ear:(@Sendable (Event)->Void)?) {
        guard let ear else {
            let rest = line.withLock { () -> (hear:@Sendable (Event)->Void,ids:[UInt32])? in
                ears.removeAll { $0.id == who }; rooms[who] = nil; sights[who] = nil; loners.remove(who)
                let next = ears.first { !loners.contains($0.id) }
                let left = order.filter { owners[$0] == who }
                if lead == who { lead = next?.id ?? ears.first?.id }
                guard let next else { return nil }
                for id in left { owners[id] = next.id }
                return (next.hear,left)
            }
            if let rest { hand(rest.ids,rest.hear) }
            sum(); return
        }
        let mine = line.withLock { () -> [UInt32] in
            ears.removeAll { $0.id == who }; ears.append((who,ear)); if alone { loners.insert(who) } else { loners.remove(who) }
            if lead == nil || !alone && lead.map(loners.contains) == true { lead = who }
            // What nobody shows yet is not for one that shows a single program.
            if alone { for id in order where owners[id] == nil { owners[id] = UUID() }; return order.filter { owners[$0] == who } }
            let mine = order.filter { id in let owner = owners[id]; return owner == who || !ears.contains { $0.id == owner } }
            for id in mine { owners[id] = who }
            return mine
        }
        ear(.sized(news.size)); hand(mine,ear)
        ear(.active(line.withLock { front }))
    }
    private func hand(_ ids:[UInt32],_ ear:@Sendable (Event)->Void) {
        let past = line.withLock { ids.compactMap { infos[$0] }.map(Event.window) + ids.compactMap { id in icons[id].map { Event.icon(id,$0) } } }
        for event in past { ear(event) }
    }
    /// The next window that opens belongs there.
    func turn(to who:UUID) { line.withLock { if ears.contains(where:{ $0.id == who }) { lead = who } } }
    /// Moves a window, with everything that belongs to it, to another one of ours.
    func give(_ id:UInt32,to who:UUID) {
        let (from,to,all) = line.withLock { () -> ((@Sendable (Event)->Void)?,(@Sendable (Event)->Void)?,[UInt32]) in
            let from = ears.first { $0.id == owners[id] }?.hear, all = [id] + order.filter { infos[$0]?.over == id }
            for one in all { owners[one] = who }
            return (from,ears.first { $0.id == who }?.hear,all)
        }
        for one in all.reversed() { from?(.gone(one)) }
        if let to { hand(all,to) }
    }
    /// Every room gets a strip of the computer's screen for itself, so that what is pressed in one is never covered by
    /// something in another. Says where its strip begins, and how large all of them are together.
    func room(_ who:UUID,_ size:CGSize) -> (shift:CGFloat,whole:CGSize) {
        let (new,at) = line.withLock { () -> (Bool,CGFloat) in
            let new = rooms[who] != size; rooms[who] = size
            var at:CGFloat = 0; for ear in ears { if ear.id == who { break }; at += rooms[ear.id]?.width ?? 0 }
            return (new,at)
        }
        if new { sum() }
        return (at,whole_)
    }
    private var whole_:CGSize { line.withLock { rooms.values.reduce(CGSize.zero) { CGSize(width:$0.width + $1.width,height:max($0.height,$1.height)) } } }
    private func sum() { let all = line.withLock { ears.count > 1 ? ears.map(\.hear) : [] }; for ear in all { ear(.shifted) } }
    private func say(_ event:Event) {
        let to = line.withLock { () -> [@Sendable (Event)->Void] in
            let id:UInt32? = switch event { case .window(let one): one.id; case .moved(let id,_),.hidden(let id),.gone(let id),.icon(let id,_),.drew(let id,_): id; default: nil }
            guard let id else { return ears.map(\.hear) }
            // A menu goes where its window is.
            if owners[id] == nil { owners[id] = infos[id].flatMap { owners[$0.over] } ?? lead }
            defer { if case .gone = event { owners[id] = nil } }
            return ears.filter { $0.id == owners[id] }.map(\.hear)
        }
        for ear in to { ear(event) }
    }
    func heard(_ value:DotValue) {
        let id = UInt32(clamping:value["id"].int)
        switch value["t"].string {
        case "win":
            let info = line.withLock { () -> SeamInfo in var one = infos[id] ?? SeamInfo(id:id); one.read(value); infos[id] = one; if !order.contains(id) { order.append(id) }; return one }
            say(.window(info))
        case "at":
            guard let frame = line.withLock({ () -> CGRect? in infos[id]?.place(value); return infos[id]?.frame }) else { return }
            say(.moved(id,frame)); redraw(frame)
        case "hidden": let was = line.withLock { () -> CGRect in infos[id]?.hidden = true; pictures[id] = nil; return infos[id]?.frame ?? .null }; say(.hidden(id)); redraw(was)
        case "gone": let was = line.withLock { () -> CGRect in defer { infos[id] = nil; pictures[id] = nil; icons[id] = nil; order.removeAll { $0 == id } }; return infos[id]?.frame ?? .null }; say(.gone(id)); redraw(was)
        case "active": line.withLock { front = id; if order.contains(id) { order.removeAll { $0 == id }; order.append(id) } }; say(.active(id))
        case "size": let size = CGSize(width:value["w"].double,height:value["h"].double); news.resized(size); say(.sized(size))
        case "icon": if let data = Data(base64Encoded:value["png"].string) { line.withLock { icons[id] = data }; say(.icon(id,data)) }
        case "refused": say(.refused(value["name"].string,value["code"].int == 3))
        case "dropped": say(.dropped(value["ok"].isOn))
        default: break
        }
    }
    private func redraw(_ area:CGRect) { let area = area.intersection(CGRect(origin:.zero,size:news.size)); if !area.isNull, !area.isEmpty { news.tell(.drew(area)) } }
    func drew(_ id:UInt32,x:Int,y:Int,width:Int,height:Int,_ pixels:UnsafeRawPointer,stride:Int? = nil) {
        guard let (picture,frame) = line.withLock({ () -> (SeamPicture,CGRect)? in
            guard let info = infos[id] else { return nil }
            let wide = Int(info.frame.width), high = Int(info.frame.height)
            if let old = pictures[id], old.width == wide, old.height == high { return (old,info.frame) }
            guard wide > 0, high > 0, wide <= 8192, high <= 8192 else { return nil }
            let new = SeamPicture(wide,high); pictures[id] = new; return (new,info.frame)
        }) else { return }
        let changed = picture.take(pixels,x:x,y:y,width:width,height:height,stride:stride)
        guard !changed.isNull else { return }
        say(.drew(id,changed)); redraw(changed.offsetBy(dx:frame.minX,dy:frame.minY))
    }
    func ended() { guard line.withLock({ defer { over = true }; return !over }) else { return }; say(.ended) }
    var isOver:Bool { line.withLock { over } }

    // MARK: What the windows are asked

    func picture(_ id:UInt32) -> SeamPicture? { line.withLock { pictures[id] } }
    var windows:[SeamInfo] { line.withLock { order.compactMap { infos[$0] } } }
    func act(_ what:String,_ id:UInt32,_ more:[String:DotValue] = [:]) { tell(.object(more.merging(["do":.text(what),"id":.number(Double(id))]) { $1 })) }
    func place(_ id:UInt32,_ frame:CGRect) { act("place",id,["x":.number(frame.minX),"y":.number(frame.minY),"w":.number(frame.width),"h":.number(frame.height)]) }
    func letters(_ dpi:Int,_ scale:Int) { tell(["do":"dpi","v":.number(Double(dpi)),"scale":.number(Double(scale))]) }
    /// Only windows that somebody can see are sent. Of the rest it is only remembered that they changed.
    func see(_ who:UUID,_ ids:Set<UInt32>) { let new = line.withLock { () -> Bool in sights[who] = ids; let all = sights.values.reduce(into:Set<UInt32>()) { $0.formUnion($1) }; defer { seen = all }; return seen != all }; if new { look_() } }
    func pace(_ milliseconds:Int) { let new = line.withLock { () -> Bool in defer { speed = milliseconds }; return speed != milliseconds }; if new { if milliseconds > 0 { tell(["do":"pace","ms":.number(Double(milliseconds))]) }; look_() } }
    private func look_() {
        let ids = line.withLock { speed == 0 ? [] : seen }
        tell(["do":"see","ids":ids.map { .list($0.sorted().map { .number(Double($0)) }) } ?? .none])
    }

    // MARK: As one screen

    func point(_ at:CGPoint,_ buttons:ScreenButtons) { base.point(at,buttons) }
    func wheel(_ at:CGPoint,across:Int,down:Int) { base.wheel(at,across:across,down:down) }
    func key(_ key:ScreenKey,down:Bool) { base.key(key,down:down) }
    func letter(_ letter:Character) { base.letter(letter) }
    func copy(_ text:String) { base.copy(text) }
    func resize(width:Int,height:Int) -> Bool { size_(width,height); return true }
    /// All windows as they lie over each other, put together when somebody asks.
    func look<T>(_ body:(UnsafeRawPointer,Int,Int,Int)->T) -> T? {
        line.lock(); defer { line.unlock() }
        let wide = Int(news.size.width), high = Int(news.size.height), bytes = wide * high * 4
        guard bytes > 0 else { return nil }
        // It is large and seldom asked for, so nobody keeps it.
        let whole = UnsafeMutableRawPointer.allocate(byteCount:bytes,alignment:16); defer { whole.deallocate() }
        memset(whole,0x18,bytes)
        for id in order.filter({ infos[$0]?.pops == false }) + order.filter({ infos[$0]?.pops == true }) {
            guard let info = infos[id], !info.hidden, let picture = pictures[id] else { continue }
            let x = Int(info.frame.minX), y = Int(info.frame.minY), left = max(0,x), right = min(wide,x + picture.width)
            guard right > left else { continue }
            picture.read { from in for row in max(0,y)..<max(max(0,y),min(high,y + picture.height)) { memcpy(whole + (row * wide + left) * 4,from + ((row - y) * picture.width + left - x) * 4,(right - left) * 4) } }
        }
        return body(whole,wide,high,wide * 4)
    }
}

/// Takes apart what arrives: a length, a kind, and either words or pixels.
enum SeamReader {
    static func run(_ fd:Int32,_ screen:@escaping ()->SeamScreen?) {
        var room = UnsafeMutableRawPointer.allocate(byteCount:1 << 16,alignment:16), size = 1 << 16
        defer { room.deallocate(); Darwin.close(fd) }
        func fill(_ to:UnsafeMutableRawPointer,_ count:Int) -> Bool {
            var at = 0
            while at < count { let n = Darwin.read(fd,to + at,count - at); if n < 0, errno == EINTR { continue }; if n <= 0 { return false }; at += n }
            return true
        }
        let head = UnsafeMutableRawPointer.allocate(byteCount:8,alignment:8)
        defer { head.deallocate() }
        while fill(head,5) {
            let count = Int(UInt32(littleEndian:head.load(as:UInt32.self))) - 1, kind = head.load(fromByteOffset:4,as:UInt8.self)
            guard count >= 0, count <= 300 << 20 else { return }
            if count > size { room.deallocate(); size = count; room = .allocate(byteCount:size,alignment:16) }
            guard fill(room,count), let screen = screen() else { return }
            if kind == 0x4A { if let value = try? JSONDecoder().decode(DotValue.self,from:Data(bytesNoCopy:room,count:count,deallocator:.none)) { screen.heard(value) } }
            else if kind == 0x50, count >= 13 {
                func two(_ at:Int) -> Int { Int(UInt16(littleEndian:room.loadUnaligned(fromByteOffset:at,as:UInt16.self))) }
                let id = UInt32(littleEndian:room.loadUnaligned(as:UInt32.self)), w = two(8), h = two(10)
                if w > 0, h > 0, count == 13 + w * h * 4 { screen.drew(id,x:two(4),y:two(6),width:w,height:h,room + 13) }
            }
        }
    }
}
