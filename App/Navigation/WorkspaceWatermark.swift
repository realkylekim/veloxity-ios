import UIKit

final class WorkspaceWatermark:UIView {
    private var tile:UIImage?
    private var line = ""
    override init(frame:CGRect) { super.init(frame:frame); backgroundColor = .clear; isUserInteractionEnabled = false; isAccessibilityElement = false; contentMode = .redraw }
    required init?(coder:NSCoder) { fatalError() }
    func update(_ mark:Object) {
        line = (mark["visible"] as? [String] ?? []).joined(separator:"   ·   ")
        tile = (mark["traces"] as? [Object])?.first.flatMap(Self.pattern)
        isHidden = tile == nil && line.isEmpty; setNeedsDisplay()
    }
    override func draw(_ rect:CGRect) {
        if let tile { UIColor(patternImage:tile).setFill(); UIRectFillUsingBlendMode(bounds,.normal) }
        if !line.isEmpty,let c = UIGraphicsGetCurrentContext() {
            c.saveGState(); c.translateBy(x:bounds.midX,y:bounds.midY); c.rotate(by:-0.32)
            let attrs:[NSAttributedString.Key:Any] = [.font:UIFont.systemFont(ofSize:14),.foregroundColor:TideTheme.ink.color.withAlphaComponent(0.16)]
            for y in stride(from:-bounds.height,to:bounds.height,by:72) { (line as NSString).draw(at:CGPoint(x:-bounds.width/2,y:y),withAttributes:attrs) }; c.restoreGState()
        }
    }
    private static func pattern(_ trace:Object)->UIImage? {
        var data = [UInt8](repeating:0,count:103); data[0...2] = [0x56,0x58,1]
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let text = trace["time"] as? String ?? ""
        let stamp = UInt32(clamping:Int((iso.date(from:text) ?? ISO8601DateFormatter().date(from:text) ?? Date()).timeIntervalSince1970))
        for i in 0..<4 { data[3+i] = UInt8(truncatingIfNeeded:stamp >> ((3-i)*8)) }
        for (i,key) in ["userId","sessionId","tenantId"].enumerated() {
            if var id = UUID(uuidString:trace[key] as? String ?? "")?.uuid { data.replaceSubrange((7+16*i)..<(23+16*i),with:withUnsafeBytes(of:&id){Array($0)}) }
        }
        let ip = Array((trace["ip"] as? String ?? "").utf8.prefix(45)); data[55] = UInt8(ip.count); data.replaceSubrange(56..<(56+ip.count),with:ip)
        var crc:UInt16 = 0xffff
        for byte in data.prefix(101) { crc ^= UInt16(byte)<<8; for _ in 0..<8 { crc = (crc & 0x8000 != 0) ? (crc<<1)^0x1021 : crc<<1 } }
        data[101] = UInt8(crc>>8); data[102] = UInt8(truncatingIfNeeded:crc)
        let bits = [1,1,1,1,0,0,0,0,1,0,1,0,1,1,0,0]+data.flatMap{ byte in (0..<8).map{Int((byte>>(7-$0))&1)} }
        let w = 672,h = 360
        var pixels = [UInt8](repeating:0,count:w*h*4)
        for y in 0..<h { for x in 0..<w {
            let bit = bits[(y/12)*28+x/24] ^ ((x/12)&1)
            let light = bit ^ (((x%12)/2+(y%12)/2)&1)
            let at = (y*w+x)*4; let v:UInt8 = light == 1 ? 2:0
            pixels[at] = v; pixels[at+1] = v; pixels[at+2] = v; pixels[at+3] = 2
        } }
        guard let provider = CGDataProvider(data:Data(pixels) as CFData),let image = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else { return nil }
        return UIImage(cgImage:image,scale:UIScreen.main.scale,orientation:.up)
    }
}
