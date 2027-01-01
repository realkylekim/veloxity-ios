import UIKit

/// How the pictures of all programs look. One choice for the dock, the launcher, the windows and the search.
struct IconLook:Codable,Equatable,Sendable {
    enum Face:String,Codable,CaseIterable,Sendable { case auto, light, dark, tinted, mono, clear }
    /// In full colour, by day and by night. Who wants them to follow the device chooses that.
    var face = Face.light, tint = "ember"
    static let tints:[String:UInt32] = ["ember":0xF08A5D,"wine":0xD9708F,"violet":0xAE8CF0,"indigo":0x8C9BF5,"blue":0x6FB4F5,"cyan":0x5ECBDD,"green":0x66C994,"lime":0xA8CC5C,"amber":0xF0BC55,"graphite":0xB9BDC6]
    private static let key = "computer.icons.look"
    @MainActor static var now:IconLook = UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(IconLook.self,from:$0) } ?? IconLook() {
        didSet { guard now != oldValue else { return }; UserDefaults.standard.set(try? JSONEncoder().encode(now),forKey:key); SeamIcon.changed() }
    }
}

/// The one place where pictures of programs are made. What belongs to Dot OS is a thing of its own, modelled and lit, with no tile
/// below it. What a program brings itself is laid on a tile under the same light. All of them stand on one line.
enum SeamIcon {
    /// Posted when a picture is ready that was missing, or when all of them look different now.
    static let ready = Notification.Name("SeamIcon.ready")
    /// The tile takes this share of the picture. Around it lies its shadow.
    static let tile:CGFloat = 448 / 512
    @MainActor private static let store:NSCache<NSString,UIImage> = { let one = NSCache<NSString,UIImage>(); one.totalCostLimit = 48 << 20; return one }()
    @MainActor private static var sources:[String:IconSource] = [:], asked:Set<String> = [], told = false, last:[String:UIImage] = [:]
    @MainActor private static var watch:Any?

    /// The picture of a program. Nothing is there for the first moment; `ready` tells when to ask again.
    @MainActor static func image(_ one:SeamProgram,_ computer:UUID,small:Bool = false) -> UIImage? {
        make("\(computer)|\(one.id)|\(one.icon?.count ?? 0)",small) { await IconStore.shared.source(one,computer:computer) }
    }
    /// The picture of a window whose program is not known.
    @MainActor static func image(window data:Data,_ program:String,small:Bool = false) -> UIImage? {
        make("?|\(program)|\(data.hashValue)",small) { await IconStore.shared.source(window:data,program:program) }
    }
    /// A drawing of our own, for what belongs to the system.
    @MainActor static func system(_ name:String,small:Bool = false) -> UIImage {
        let look = resolved, key = "=\(name)|\(small)|\(look)|\(today)" as NSString
        if let hit = store.object(forKey:key) { return hit }
        let made = press(.pack(name),look,small ? 96 : 256); store.setObject(made,forKey:key,cost:small ? 40_000 : 262_144); return made
    }
    @MainActor private static func make(_ id:String,_ small:Bool,_ source:@escaping @Sendable () async -> IconSource) -> UIImage? {
        if watch == nil { watch = NotificationCenter.default.addObserver(forName:IconStore.changed,object:nil,queue:.main) { note in let id = note.object as? String; MainActor.assumeIsolated { for key in sources.keys where id == nil || key.contains("|\(id!)|") { sources[key] = nil }; for key in last.keys where id == nil || key.contains("|\(id!)|") { last[key] = nil }; store.removeAllObjects(); changed() } } }
        let look = resolved, slot = "\(id)|\(small)", key = "\(slot)|\(look)|\(today)"
        if let hit = store.object(forKey:key as NSString) { return hit }
        if asked.insert(key).inserted {
            let known = sources[id]
            Task {
                let from:IconSource; if let known { from = known } else { from = await source() }
                let made = await Task.detached(priority:.userInitiated) { press(from,look,small ? 96 : 256) }.value
                asked.remove(key); sources[id] = from; store.setObject(made,forKey:key as NSString,cost:small ? 40_000 : 262_144); last[slot] = made; tell()
            }
        }
        // While another look is made the one before stays, so nothing blinks.
        return last[slot]
    }
    /// Many pictures get ready at once. One word is enough for all of them.
    @MainActor private static func tell() { guard !told else { return }; told = true; Task { try? await Task.sleep(for:.milliseconds(30)); told = false; NotificationCenter.default.post(name:ready,object:nil) } }
    /// The person chose another look, or another picture for one program.
    static let restyled = Notification.Name("SeamIcon.restyled")
    @MainActor static func changed() { tell(); NotificationCenter.default.post(name:restyled,object:nil) }
    /// Automatic is what the device shows.
    @MainActor private static var resolved:IconLook { var look = IconLook.now; if look.face == .auto { look.face = UIApplication.shared.homeWindow?.windowScene?.traitCollection.userInterfaceStyle == .light ? .light : .dark }; if look.face != .tinted { look.tint = "" }; return look }
    /// The same picture as bytes, for the dock inside of a computer.
    @MainActor static func png(_ one:SeamProgram,_ computer:UUID) async -> Data {
        let from = await IconStore.shared.source(one,computer:computer), look = resolved
        return await Task.detached { press(from,look,128).pngData() ?? Data() }.value
    }

    /// The calendar shows which day it is, so the pictures of yesterday do not hold today.
    @MainActor private static var today:Int { Calendar.current.component(.day,from:.now) }
    nonisolated private static func date(_ side:CGFloat) {
        let day = Calendar.current.component(.day,from:.now).formatted(.number.grouping(.never)), form = DateFormatter(); form.locale = .autoupdatingCurrent; form.setLocalizedDateFormatFromTemplate("MMM")
        func put(_ text:String,_ size:CGFloat,_ weight:UIFont.Weight,_ colour:UIColor,_ at:CGPoint,_ most:CGFloat) {
            var font = UIFont.systemFont(ofSize:size * side,weight:weight), room = (text as NSString).size(withAttributes:[.font:font])
            if room.width > most * side { font = font.withSize(font.pointSize * most * side / room.width); room = (text as NSString).size(withAttributes:[.font:font]) }
            (text as NSString).draw(at:CGPoint(x:at.x * side - room.width / 2,y:at.y * side - room.height / 2),withAttributes:[.font:font,.foregroundColor:colour])
        }
        put(form.string(from:.now),0.125,.semibold,UIColor(white:1,alpha:0.96),CGPoint(x:0.5,y:0.225),0.4)
        put(day,0.42,.semibold,UIColor(white:0.17,alpha:1),CGPoint(x:0.5,y:0.61),0.7)
    }

    // MARK: Layers

    /// The outline of every tile, a square that swells evenly to its sides.
    nonisolated static func outline(_ box:CGRect) -> UIBezierPath {
        let path = UIBezierPath(), half = box.width / 2
        for n in 0..<160 { let t = CGFloat(n) / 80 * .pi, c = cos(t), s = sin(t), p = CGPoint(x:box.midX + half * copysign(pow(abs(c),2 / 4.8),c),y:box.midY + half * copysign(pow(abs(s),2 / 4.8),s)); n == 0 ? path.move(to:p) : path.addLine(to:p) }
        path.close(); return path
    }
    private static func paint(_ hex:UInt32,_ alpha:CGFloat = 1) -> UIColor { UIColor(red:CGFloat(hex >> 16 & 255) / 255,green:CGFloat(hex >> 8 & 255) / 255,blue:CGFloat(hex & 255) / 255,alpha:alpha) }
    nonisolated static func press(_ source:IconSource,_ look:IconLook,_ side:CGFloat) -> UIImage {
        let form = UIGraphicsImageRendererFormat(); form.scale = 1; form.opaque = false
        let all = CGRect(x:0,y:0,width:side,height:side), edge = side * (1 - tile) / 2, box = all.insetBy(dx:edge,dy:edge), shape = outline(box)
        if case .pack(let name) = source {
            return UIGraphicsImageRenderer(size:all.size,format:form).image { context in
                let c = context.cgContext, picture = UIImage(named:"os.app." + name); c.interpolationQuality = .high
                c.saveGState(); c.setShadow(offset:CGSize(width:0,height:side * 0.014),blur:side * 0.03,color:UIColor.black.withAlphaComponent(look.face == .clear ? 0.2 : 0.42).cgColor); picture?.draw(in:all); c.restoreGState()
                if look.face == .clear { c.setBlendMode(.clear); c.fill(all); c.setBlendMode(.normal); c.setAlpha(0.72) }
                if look.face != .light, look.face != .dark, look.face != .auto { thing(picture,all,look,true,c,shape) }
                if name == "calendar" { date(side) }
            }
        }
        let subject:UIImage?, ground:IconGrounds.Ground, whole:Bool, own:Bool, below:Bool
        switch source {
        case .pack: return UIImage()
        case .made(let parts): subject = UIImage(cgImage:parts.subject); ground = parts.ground; whole = parts.whole; own = false; below = false
        }
        let made = UIGraphicsImageRenderer(size:all.size,format:form).image { context in
            let c = context.cgContext; c.interpolationQuality = .high
            UIImage(named:"os.tile.shadow")?.draw(in:all,blendMode:.normal,alpha:look.face == .clear ? 0.45 : 1)
            let tones:(UIColor,UIColor) = switch look.face {
            case .light,.auto: (paint(ground.top),paint(ground.low))
            case .dark: (paint(ground.darkTop),paint(ground.darkLow))
            case .tinted: (paint(0x3A3A3F),paint(0x1B1B1E))
            case .mono: (paint(0xF6F5F2),paint(0xD3D1CB))
            case .clear: (UIColor(white:1,alpha:0.34),UIColor(white:1,alpha:0.13))
            }
            c.saveGState(); shape.addClip()
            if look.face == .clear { c.setBlendMode(.clear); c.fill(all); c.setBlendMode(.normal) }
            if let fade = CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB),colors:[tones.0.cgColor,tones.1.cgColor] as CFArray,locations:[0,1]) { c.drawLinearGradient(fade,start:CGPoint(x:0,y:box.minY),end:CGPoint(x:0,y:box.maxY),options:[]) }
            c.restoreGState()
            let shine = UIImage(named:"os.tile.shine")
            if !below, !whole || !own { shine?.draw(in:all,blendMode:.normal,alpha:1) }
            thing(subject,all,look,own,c,shape)
            if below { shine?.draw(in:all,blendMode:.normal,alpha:1) }
        }
        return made
    }
    /// The thing on the tile. Without its colours it keeps its light and shade, so it stays the same thing.
    private static func thing(_ subject:UIImage?,_ all:CGRect,_ look:IconLook,_ own:Bool,_ c:CGContext,_ shape:UIBezierPath) {
        guard let subject else { return }
        let plain = look.face == .light || look.face == .dark || look.face == .auto, side = all.width
        c.saveGState(); defer { c.restoreGState() }
        // What others have drawn gets the shadow that ours already has.
        if !own { shape.addClip(); c.setShadow(offset:CGSize(width:0,height:side * 0.012),blur:side * 0.03,color:UIColor.black.withAlphaComponent(0.34).cgColor) }
        c.beginTransparencyLayer(auxiliaryInfo:nil); defer { c.endTransparencyLayer() }
        c.setShadow(offset:.zero,blur:0,color:nil)
        subject.draw(in:all)
        guard !plain else { return }
        let hue:UIColor = look.face == .tinted ? paint(IconLook.tints[look.tint] ?? 0xF08A5D) : look.face == .clear ? .white : paint(0x55534F)
        c.setBlendMode(.color); c.setFillColor(look.face == .tinted ? hue.cgColor : UIColor(white:0.5,alpha:1).cgColor); c.fill(all)
        // Lifted for a dark ground, held down on paper.
        c.setBlendMode(look.face == .mono ? .multiply : .screen); c.setFillColor(look.face == .mono ? UIColor(white:0.86,alpha:1).cgColor : hue.withAlphaComponent(look.face == .clear ? 0.5 : 0.3).cgColor); c.fill(all)
        c.setBlendMode(.destinationIn); subject.draw(in:all,blendMode:.destinationIn,alpha:1)
    }
}

/// The dock on the desktop inside of a computer shows the same pictures. They are sent when they changed, all at once.
@MainActor enum IconGift {
    private static var jobs:[UUID:Task<Void,Never>] = [:], sent:[ObjectIdentifier:Int] = [:]
    static func send(_ session:ComputerSession,again:Bool = false) {
        guard session.parts, session.shape == .desktop, let link = session.link as? LinuxLink else { return }
        // Every change of the computer comes by here. What is on its way stays on its way, unless all pictures are new.
        if jobs[session.id] != nil, !again { return }
        jobs[session.id]?.cancel()
        let id = session.id
        jobs[id] = Task { [weak session] in
            defer { if !Task.isCancelled { jobs[id] = nil } }
            try? await Task.sleep(for:.seconds(1))
            guard !Task.isCancelled, let session else { return }
            if session.programs.isEmpty { await session.reload() }
            let own = ObjectIdentifier(link)
            guard again || sent[own] != session.programs.count else { return }
            var all:[String:Data] = [:]
            for one in session.programs.prefix(80) where ProgramIcons.valid(one.id) { guard !Task.isCancelled else { return }; let data = await SeamIcon.png(one,session.id); if !data.isEmpty { all[one.id] = data } }
            // What does not arrive now arrives with the next change. The desktop has pictures of its own until then.
            if !Task.isCancelled, (try? await link.give(icons:all)) != nil { sent[own] = session.programs.count }
        }
    }
}
