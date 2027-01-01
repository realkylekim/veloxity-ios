import Combine
import SwiftUI
import UIKit

/// The pictures a program names, as drawings of this app where there is one, and otherwise as the computer draws them.
@MainActor final class NativeIcons {
    static let shared = NativeIcons()
    static let ready = Notification.Name("computer.native.icon")
    private var all:[String:UIImage] = [:], asked:Set<String> = [], watch:[ObjectIdentifier:AnyCancellable] = [:]
    private static var known:[String:String?] = [:]
    /// Places, devices and signs are no commands, so they stand here.
    private static let places:[String:String] = ["xc_crosshair":"scope","crosshair":"scope","find-location":"scope",
        "user-home":"house","go-home":"house","user-desktop":"desktopcomputer","user-trash":"trash","folder":"folder","inode-directory":"folder","folder-documents":"doc.text","folder-download":"arrow.down.to.line","folder-downloads":"arrow.down.to.line","folder-music":"music.note","folder-pictures":"photo","folder-videos":"film","folder-publicshare":"person.2","folder-templates":"doc.plaintext","folder-remote":"network","folder-recent":"clock.arrow.circlepath","folder-root":"internaldrive",
        "drive-harddisk":"internaldrive","drive-removable-media":"externaldrive","drive-optical":"circle.dotted","media-optical":"circle.dotted","computer":"desktopcomputer","network":"network","network-workgroup":"network","network-server":"server.rack","system-file-manager":"folder","applications-other":"square.grid.2x2","applications-system":"gearshape",
        "dialog-information":"info.circle","dialog-warning":"exclamationmark.triangle","dialog-error":"exclamationmark.circle","dialog-question":"questionmark.circle","dialog-password":"key","security-high":"lock.shield","audio-volume":"speaker.wave.2","battery":"bolt.fill","mail":"envelope","weather":"cloud.sun","input-keyboard":"keyboard","printer":"printer","camera":"camera",
        "text-x-generic":"doc.text","text-x-script":"curlybraces","image-x-generic":"photo","audio-x-generic":"music.note","video-x-generic":"film","package-x-generic":"archivebox","application-x-executable":"command.any","x-office-document":"doc.richtext","x-office-spreadsheet":"tablecells","emblem-favorite":"heart","starred":"star","pan-down":"chevron.down","pan-up":"chevron.up","pan-end":"chevron.forward","pan-start":"chevron.backward","open-menu":"line.3.horizontal","application-menu":"line.3.horizontal","view-more":"ellipsis"
    ]
    /// The drawing of this app for what a program calls its picture.
    static func drawn(_ name:String) -> String? {
        guard !name.isEmpty else { return nil }
        if let found = known[name] { return found }
        var key = name.lowercased(); if key.hasSuffix("-symbolic") { key.removeLast(9) }
        // First as it is, then the general one that is in the name of a special one.
        var found = places[key] ?? PartNode(["id":"x","at":0,"kind":"label","icon":.text(name)]).flatMap { CommandSense.read($0)?.glyph }
        while found == nil, let dash = key.lastIndex(of:"-") { key = String(key[..<dash]); found = places[key] }
        known[name] = .some(found); return found
    }
    /// The picture of the computer. Asked for once, and there a moment later.
    func image(_ name:String,_ link:NativeLink?,size:Int = 96) -> UIImage? {
        guard !name.isEmpty else { return nil }
        if let image = all[name] { return image }
        guard let link, asked.insert(name).inserted else { return nil }
        if watch[ObjectIdentifier(link)] == nil {
            watch[ObjectIdentifier(link)] = link.icons.sink { [weak self] name,data in
                guard let self, let image = UIImage(data:data,scale:2) else { return }
                if all.count > 600 { all = [:]; asked = [] }
                all[name] = image; NotificationCenter.default.post(name:Self.ready,object:name)
            }
        }
        link.icon(name,size:size); return nil
    }

    // MARK: A drawing for what nobody has drawn yet

    /// What a command is about, and what it does to it.
    private static let things:[(String,String)] = [("paste","doc.on.clipboard"),("tab size","text.tab"),("tab width","text.tab"),("tabs to spaces","text.tab"),("spaces to tabs","text.tab"),("filetype","doc.text"),("auto indent","text.indent"),("viewer","eye"),("read only","lock"),("folder","folder"),("directory","folder"),("window","macwindow"),("tab","macwindow"),("document","doc.text"),("file","doc"),("page","doc"),("line","text.alignleft"),("paragraph","text.alignleft"),("word","textformat"),("text","textformat"),("case","textformat"),("selection","select.all"),("image","photo"),("picture","photo"),("table","tablecells"),("column","columns"),("row","list.bullet"),("list","list.bullet"),("message","envelope"),("key","key"),("password","key"),("user","person"),("account","person"),("server","server.rack"),("network","network"),("disk","internaldrive"),("drive","internaldrive"),("volume","internaldrive"),("device","externaldrive"),("package","shippingbox"),("color","paintpalette"),("theme","paintbrush"),("font","textformat"),("sound","speaker.wave.2"),("audio","speaker.wave.2"),("video","film"),("date","calendar"),("time","clock"),("process","cpu"),("plugin","puzzlepiece.extension"),("desktop","desktopcomputer"),("panel","rectangle.split.2x1"),("bookmark","bookmark"),("language","globe"),("encoding","globe"),("layer","square.3.layers.3d"),("note","note"),("log","list.bullet.rectangle"),("error","exclamationmark.circle"),("special","star"),("history","clock")]
    private static let deeds:[(String,String)] = [("new","plus"),("add","plus"),("insert","plus"),("create","plus"),("remove","minus"),("delete","minus"),("move up","arrow.up"),("move down","arrow.down"),("move","arrow.up.arrow.down"),("up","arrow.up"),("down","arrow.down"),("next","arrow.right"),("previous","arrow.left"),("send","arrow.up"),("import","arrow.down"),("export","arrow.up"),("find","magnifyingglass"),("search","magnifyingglass"),("edit","pencil"),("change","pencil"),("convert","repeat"),("transform","repeat"),("clear","xmark"),("close","xmark"),("lock","lock"),("check","checkmark"),("apply","checkmark"),("select","checkmark"),("show","eye"),("view","eye"),("hide","eye.slash"),("settings","gearshape"),("configure","gearshape"),("run","play.fill"),("start","play.fill"),("stop","stop.fill"),("upper","arrow.up"),("lower","arrow.down")]
    private static var made:[String:UIImage?] = [:]
    /// Made of two of our drawings: the thing, and in its corner what happens to it. Nothing when the name says neither.
    static func composed(_ title:String) -> UIImage? {
        let words = title.lowercased(); guard !words.isEmpty else { return nil }
        if let done = made[words] { return done }
        let parts = Set(words.split { !$0.isLetter }.map(String.init))
        func has(_ word:String) -> Bool { word.contains(" ") ? words.contains(word) : parts.contains(word) || parts.contains(word + "s") }
        let thing = things.first { has($0.0) }?.1, deed = deeds.first { has($0.0) }?.1
        // Without a thing, what happens is the picture.
        guard thing != nil || deed == nil else { let image = deed.flatMap { glyph($0,withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.regular)) }; made[words] = .some(image); return image }
        let image:UIImage? = thing.flatMap { glyph($0,withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.regular)) }.map { base in
            guard let deed, let badge = glyph(deed,withConfiguration:UIImage.SymbolConfiguration(pointSize:9,weight:.bold)) else { return base.withRenderingMode(.alwaysTemplate) }
            let side = CGSize(width:24,height:24)
            return UIGraphicsImageRenderer(size:side).image { context in
                let scale = min(1,20 / max(base.size.width,base.size.height)), size = CGSize(width:base.size.width * scale,height:base.size.height * scale), at = CGPoint(x:17.6,y:17.6)
                base.withTintColor(.black).draw(in:CGRect(x:1,y:1,width:size.width,height:size.height))
                context.cgContext.setBlendMode(.clear); context.cgContext.fillEllipse(in:CGRect(x:at.x - 6.6,y:at.y - 6.6,width:13.2,height:13.2)); context.cgContext.setBlendMode(.normal)
                let small = min(1,9.5 / max(badge.size.width,badge.size.height)); badge.withTintColor(.black).draw(in:CGRect(x:at.x - badge.size.width * small / 2,y:at.y - badge.size.height * small / 2,width:badge.size.width * small,height:badge.size.height * small))
            }.withRenderingMode(.alwaysTemplate)
        }
        if made.count > 500 { made = [:] }
        made[words] = .some(image); return image
    }
}
