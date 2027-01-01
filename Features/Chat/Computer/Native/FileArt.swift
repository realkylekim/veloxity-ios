import UIKit

/// The pictures of files and folders, all drawn on one grid: a folder is two leaves of its color with a sign cut into the front
/// one, a file is a sheet with a turned corner that wears the color of what is in it.
@MainActor enum FileArt {
    struct Kind:Hashable { let color:UInt32, sign:String?, word:String? }
    private static var made = NSCache<NSString,UIImage>()

    private static let folders:[String:(UInt32,String)] = [
        "documents":(0x4E7FE0,"doc.text"),"downloads":(0x2FA37C,"arrow.down.to.line"),"music":(0xD8568F,"music.note"),"pictures":(0x1E9DB0,"photo"),"videos":(0x8763D9,"film"),"desktop":(0x5B7088,"desktopcomputer"),"projects":(0xE0762E,"chevron.left.forwardslash.chevron.right"),"notes":(0xD9A11E,"note"),"public":(0x5B7088,"person.2"),"templates":(0x5B7088,"doc.plaintext"),"shared":(0x4E7FE0,"person.2"),"home":(0x4E7FE0,"house")
    ]
    static func kind(_ item:GuestItem) -> Kind {
        let ending = (item.name as NSString).pathExtension.lowercased(), mime = item.mime
        switch ending {
        case "swift","c","h","cpp","cc","rs","go","py","js","ts","tsx","jsx","java","kt","rb","php","sh","lua","html","css","json","xml","yml","yaml","toml","sql": return Kind(color:0x3E6BD6,sign:"curlybraces",word:ending)
        case "md","txt","log","ini","conf","cfg","rtf": return Kind(color:0x6B7787,sign:"text.alignleft",word:ending)
        case "pdf": return Kind(color:0xD64539,sign:"doc.richtext",word:"pdf")
        case "xls","xlsx","ods","csv","tsv": return Kind(color:0x23945D,sign:"tablecells",word:ending)
        case "ppt","pptx","odp","key": return Kind(color:0xE0762E,sign:"play",word:ending)
        case "doc","docx","odt": return Kind(color:0x4E7FE0,sign:"doc.text",word:ending)
        case "deb","rpm","apk","appimage","exe","msi","flatpak": return Kind(color:0x8763D9,sign:"shippingbox",word:ending)
        case "iso","img","dmg": return Kind(color:0x5B7088,sign:"internaldrive",word:ending)
        case "ttf","otf","woff","woff2": return Kind(color:0x5B7088,sign:"textformat",word:ending)
        case "sqlite","db": return Kind(color:0x1E9DB0,sign:"cylinder.split.1x2",word:ending)
        default: break
        }
        if mime.hasPrefix("image/") { return Kind(color:0x1E9DB0,sign:"photo",word:ending) }
        if mime.hasPrefix("audio/") { return Kind(color:0xD8568F,sign:"music.note",word:ending) }
        if mime.hasPrefix("video/") { return Kind(color:0x8763D9,sign:"film",word:ending) }
        if mime.contains("zip") || mime.contains("compressed") || mime.contains("tar") || mime.contains("archive") { return Kind(color:0xC98A16,sign:"archivebox",word:ending) }
        if mime.hasPrefix("text/") { return Kind(color:0x6B7787,sign:"text.alignleft",word:ending) }
        return Kind(color:0x8C95A3,sign:nil,word:ending.isEmpty || ending.count > 5 ? nil : ending)
    }
    static func image(_ item:GuestItem,_ side:CGFloat) -> UIImage {
        switch item.kind {
        case .folder: let found = folders[item.name.lowercased()]; return folder(found?.0 ?? 0x5E8BC9,found?.1,side,empty:false)
        case .volume: return folder(0x5B7088,"internaldrive",side,empty:false)
        case .link where !item.broken && (item.target ?? "").hasSuffix("/"): return folder(0x5E8BC9,"link",side,empty:false)
        case .link: return sheet(Kind(color:item.broken ? 0xB9574E : 0x5B7088,sign:item.broken ? "link.badge.minus" : "link",word:nil),side)
        case .program: return sheet(Kind(color:0x4E7FE0,sign:"command.any",word:nil),side)
        default: return sheet(kind(item),side)
        }
    }
    private static func color(_ hex:UInt32,_ light:CGFloat = 0) -> UIColor {
        func one(_ shift:UInt32) -> CGFloat { let v = CGFloat(hex >> shift & 255) / 255; return light >= 0 ? v + (1 - v) * light : v * (1 + light) }
        return UIColor(red:one(16),green:one(8),blue:one(0),alpha:1)
    }
    private static func once(_ key:String,_ side:CGFloat,_ draw:@escaping (CGContext)->Void) -> UIImage {
        let name = "\(key)-\(Int(side))" as NSString
        if let image = made.object(forKey:name) { return image }
        let image = UIGraphicsImageRenderer(size:CGSize(width:side,height:side)).image { $0.cgContext.scaleBy(x:side / 64,y:side / 64); draw($0.cgContext) }
        made.setObject(image,forKey:name); return image
    }
    private static func fill(_ c:CGContext,_ path:UIBezierPath,_ top:UIColor,_ low:UIColor) {
        c.saveGState(); path.addClip(); let box = path.bounds
        c.drawLinearGradient(CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:[top.cgColor,low.cgColor] as CFArray,locations:[0,1])!,start:CGPoint(x:0,y:box.minY),end:CGPoint(x:0,y:box.maxY),options:[]); c.restoreGState()
    }
    static func folder(_ hex:UInt32,_ sign:String?,_ side:CGFloat,empty:Bool) -> UIImage {
        once("folder-\(hex)-\(sign ?? "")",side) { c in
            let back = UIBezierPath(); back.move(to:CGPoint(x:5,y:18)); back.addCurve(to:CGPoint(x:12,y:11),controlPoint1:CGPoint(x:5,y:13.5),controlPoint2:CGPoint(x:7.5,y:11)); back.addLine(to:CGPoint(x:22,y:11)); back.addCurve(to:CGPoint(x:28,y:13.6),controlPoint1:CGPoint(x:24.6,y:11),controlPoint2:CGPoint(x:26.4,y:11.8)); back.addLine(to:CGPoint(x:30.6,y:16.4)); back.addLine(to:CGPoint(x:52,y:16.4)); back.addCurve(to:CGPoint(x:59,y:23.4),controlPoint1:CGPoint(x:56.5,y:16.4),controlPoint2:CGPoint(x:59,y:19)); back.addLine(to:CGPoint(x:59,y:42)); back.addLine(to:CGPoint(x:5,y:42)); back.close()
            fill(c,back,color(hex,-0.12),color(hex,-0.26))
            // A sheet looks out between the two leaves.
            let paper = UIBezierPath(roundedRect:CGRect(x:10,y:19.6,width:44,height:20),cornerRadius:4); UIColor.white.withAlphaComponent(0.82).setFill(); paper.fill()
            let front = UIBezierPath(roundedRect:CGRect(x:4,y:24,width:56,height:31),cornerRadius:8.5); fill(c,front,color(hex,0.16),color(hex))
            if let sign, let image = glyph(sign,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.semibold)) {
                let scale = min(1,19 / max(image.size.width,image.size.height)), size = CGSize(width:image.size.width * scale,height:image.size.height * scale)
                image.withTintColor(color(hex,-0.42).withAlphaComponent(0.62)).draw(in:CGRect(x:32 - size.width / 2,y:39.5 - size.height / 2,width:size.width,height:size.height))
            }
        }
    }
    static func sheet(_ kind:Kind,_ side:CGFloat) -> UIImage {
        once("sheet-\(kind.color)-\(kind.sign ?? "")-\(kind.word ?? "")",side) { c in
            let page = UIBezierPath(); page.move(to:CGPoint(x:12,y:13)); page.addCurve(to:CGPoint(x:19,y:5),controlPoint1:CGPoint(x:12,y:8),controlPoint2:CGPoint(x:14.4,y:5)); page.addLine(to:CGPoint(x:38,y:5)); page.addLine(to:CGPoint(x:52,y:19)); page.addLine(to:CGPoint(x:52,y:51)); page.addCurve(to:CGPoint(x:45,y:59),controlPoint1:CGPoint(x:52,y:56.4),controlPoint2:CGPoint(x:49.6,y:59)); page.addLine(to:CGPoint(x:19,y:59)); page.addCurve(to:CGPoint(x:12,y:51),controlPoint1:CGPoint(x:14.4,y:59),controlPoint2:CGPoint(x:12,y:56.4)); page.close()
            fill(c,page,UIColor(white:1,alpha:1),color(kind.color,0.86))
            color(kind.color,0.55).setStroke(); page.lineWidth = 1.2; page.stroke()
            let corner = UIBezierPath(); corner.move(to:CGPoint(x:38,y:5)); corner.addLine(to:CGPoint(x:38,y:14)); corner.addCurve(to:CGPoint(x:43,y:19),controlPoint1:CGPoint(x:38,y:17.4),controlPoint2:CGPoint(x:39.6,y:19)); corner.addLine(to:CGPoint(x:52,y:19)); corner.close(); fill(c,corner,color(kind.color,0.62),color(kind.color,0.4))
            if let sign = kind.sign, let image = glyph(sign,withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.medium)) {
                let scale = min(1,20 / max(image.size.width,image.size.height)), size = CGSize(width:image.size.width * scale,height:image.size.height * scale); image.withTintColor(color(kind.color)).draw(in:CGRect(x:32 - size.width / 2,y:31 - size.height / 2,width:size.width,height:size.height))
            }
            if let word = kind.word?.uppercased(), !word.isEmpty, side >= 40 {
                let text = NSAttributedString(string:String(word.prefix(5)),attributes:[.font:UIFont.face(ofSize:9,weight:.bold),.foregroundColor:color(kind.color,-0.12)]), size = text.size(); text.draw(at:CGPoint(x:32 - size.width / 2,y:45.4))
            }
        }
    }
}
