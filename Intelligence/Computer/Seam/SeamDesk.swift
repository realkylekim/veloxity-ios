import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The windows of a Windows computer, each by itself (RemoteApp). It turns what the connection says into what `SeamScreen`
/// understands, and the other way round. Everything that comes in does so on the thread of the connection.
final class SeamDesk:@unchecked Sendable {
    weak var screen:SeamScreen?
    weak var desk:DeskScreen?
    private let line = NSLock()
    private var known:[UInt32:[String:DotValue]] = [:], states:[UInt32:UInt32] = [:], seen:Set<UInt32>?, stale:Set<UInt32> = [], agreed = false
    /// Whether the computer took part in this at all.
    var ready:Bool { line.withLock { agreed } }
    func agree() { line.withLock { agreed = true } }

    // MARK: What comes in

    /// What a window is, from the way it was made there.
    static func words(_ id:UInt32,_ owner:UInt32,_ frame:CGRect,_ title:String,style:UInt32,extended:UInt32,state:UInt32) -> [String:DotValue] {
        let caption = style & 0x00C0_0000 == 0x00C0_0000, free = extended & (0x80 | 0x08 | 0x0800_0000) != 0
        let pops = style & 0x8000_0000 != 0 && !caption && (owner != 0 || free)
        var all:[String:DotValue] = ["t":"win","id":.number(Double(id)),"x":.number(frame.minX),"y":.number(frame.minY),"w":.number(frame.width),"h":.number(frame.height),
            "title":.text(title),"over":.number(Double(owner)),"pop":.flag(pops),"hint":.flag(pops && extended & 0x20 != 0),"dialog":.flag(!pops && owner != 0),"large":.flag(state == 3)]
        // Without an edge to pull at it has one size.
        if !pops, style & 0x0004_0000 == 0 { let size = DotValue.list([.number(frame.width),.number(frame.height)]); all["least"] = size; all["most"] = size }
        return all
    }
    func window(_ one:VXDeskWindow) {
        var words = Self.words(one.id,one.owner,CGRect(x:Int(one.x),y:Int(one.y),width:Int(one.width),height:Int(one.height)),one.title.map { String(cString:$0) } ?? "",style:one.style,extended:one.extended,state:one.state)
        let was = line.withLock { () -> UInt32? in if let program = known[one.id]?["class"] { words["class"] = program }; known[one.id] = words; defer { states[one.id] = one.state }; return states[one.id] }
        // 0 is hidden and 2 is minimized.
        if one.state == 0 || one.state == 2 { if was != one.state { screen?.heard(["t":"hidden","id":.number(Double(one.id))]) } } else { screen?.heard(.object(words)); if was == 0 || was == 2 { desk?.again(one.id) } }
    }
    func program(_ id:UInt32,_ name:String) {
        let words = line.withLock { () -> [String:DotValue]? in known[id]?["class"] = .text(name); return states[id] == 0 || states[id] == 2 ? nil : known[id] }
        if let words { screen?.heard(.object(words)) }
    }
    func gone(_ id:UInt32) { line.withLock { known[id] = nil; states[id] = nil; stale.remove(id) }; screen?.heard(["t":"gone","id":.number(Double(id))]) }
    func front(_ id:UInt32) { screen?.heard(["t":"active","id":.number(Double(id))]) }
    func icon(_ id:UInt32,_ image:CGImage) {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { return }
        CGImageDestinationAddImage(to,image,nil)
        if CGImageDestinationFinalize(to) { screen?.heard(["t":"icon","id":.number(Double(id)),"png":.text((data as Data).base64EncodedString())]) }
    }
    /// What nobody sees is not even copied. It is only remembered that it changed.
    func drew(_ id:UInt32,_ x:Int,_ y:Int,_ width:Int,_ height:Int,_ pixels:UnsafeRawPointer,_ stride:Int) {
        guard line.withLock({ if let seen, !seen.contains(id) { stale.insert(id); return false }; return true }) else { return }
        screen?.drew(id,x:x,y:y,width:width,height:height,pixels,stride:stride)
    }
    func refused(_ program:String,_ code:Int) { screen?.heard(["t":"refused","name":.text(program),"code":.number(Double(code))]) }

    // MARK: What goes out

    func tell(_ value:DotValue) {
        let id = UInt32(clamping:value["id"].int)
        switch value["do"].string {
        case "place": desk?.place(id,CGRect(x:value["x"].double,y:value["y"].double,width:value["w"].double,height:value["h"].double))
        case "show": if line.withLock({ states[id] == 2 }) { desk?.command(id,0xF120) }; desk?.front(id)
        case "close": desk?.command(id,0xF060)
        case "hide": desk?.command(id,0xF020)
        case "large","full": desk?.command(id,value["on"].isOn ? 0xF030 : 0xF120)
        case "again": desk?.again(id)
        case "see":
            let ids:Set<UInt32>? = if case .list(let all) = value["ids"] { Set(all.map { UInt32(clamping:$0.int) }) } else { nil }
            let (late,rested,rests) = line.withLock { () -> (Set<UInt32>,Bool,Bool) in
                let was = seen; seen = ids
                let late = ids.map { stale.intersection($0) } ?? stale
                stale.subtract(late); return (late,was?.isEmpty == true,ids?.isEmpty == true)
            }
            if rests != rested { desk?.rest(rests) }
            for id in late { desk?.again(id) }
        default: break
        }
    }
}

extension SeamProgram {
    /// Windows has no list of its programs for others, so these are the ones every Windows has, and whatever was opened before.
    static func windows(_ shelf:SeamShelf) -> [SeamProgram] {
        var ids = ["explorer.exe","notepad.exe","mspaint.exe","powershell.exe","taskmgr.exe"]
        for id in shelf.recent + shelf.loved + (shelf.pinned ?? []) where !ids.contains(id) { ids.append(id) }
        return ids.map(windows)
    }
    /// A path, a name, or "||" and the name somebody published it under.
    static func windows(_ id:String) -> SeamProgram {
        let names = ["explorer.exe":"Explorer","notepad.exe":"Notepad","mspaint.exe":"Paint","powershell.exe":"PowerShell","taskmgr.exe":"Task Manager"]
        let file = String((id.hasPrefix("||") ? String(id.dropFirst(2)) : id).split(separator:"\\").last ?? Substring(id)), plain = file.lowercased().hasSuffix(".exe") ? String(file.dropLast(4)) : file
        var one = SeamProgram(id:id)
        one.name = names[id] ?? plain.prefix(1).uppercased() + plain.dropFirst(); one.classes = [file.lowercased(),plain.lowercased() + ".exe"]
        one.group = switch id { case "explorer.exe": .files; case "notepad.exe": .office; case "mspaint.exe": .making; case "powershell.exe","taskmgr.exe": .system; default: .other }
        return one
    }
}
