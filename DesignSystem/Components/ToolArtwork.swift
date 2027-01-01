import UIKit

/// The same illustrations appear at tile and sticker sizes. All geometry uses
/// a 40 pt artboard so small details survive at display scale.
@MainActor enum ToolArtwork: String, CaseIterable {
    case files, agents, studio, history, plugins, settings, projects, scheduled, character, skills, vault, health, prompts, starmesh

    private static let cache = NSCache<NSString, UIImage>()

    func image(size: CGFloat = 34) -> UIImage {
        let key = "\(rawValue)-\(size)" as NSString
        if let image = Self.cache.object(forKey:key) { return image }
        let image = UIGraphicsImageRenderer(size:CGSize(width:size,height:size)).image { context in
            let c = context.cgContext
            c.scaleBy(x:size/40,y:size/40)
            paint(c)
        }.withRenderingMode(.alwaysOriginal)
        Self.cache.setObject(image,forKey:key)
        return image
    }

    private func paint(_ c: CGContext) {
        typealias Path = UIBezierPath
        func color(_ rgb:Int) -> CGColor {
            UIColor(red:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1).cgColor
        }
        func rect(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) -> CGRect { CGRect(x:x,y:y,width:w,height:h) }
        func fill(_ path:Path,_ light:Int,_ dark:Int) {
            let b = path.bounds
            c.saveGState()
            path.addClip()
            let gradient = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:[color(light),color(dark)] as CFArray,locations:nil)!
            c.drawLinearGradient(gradient,start:b.origin,end:CGPoint(x:b.midX,y:b.maxY),options:[.drawsAfterEndLocation])
            c.restoreGState()
        }
        func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat,_ a:Int,_ b:Int) {
            fill(Path(roundedRect:rect(x,y,w,h),cornerRadius:r),a,b)
        }
        func ball(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat,_ a:Int,_ b:Int) {
            fill(Path(ovalIn:rect(x-r,y-r,r*2,r*2)),a,b)
        }
        func tilt(_ degrees:CGFloat,_ body:()->Void) {
            c.saveGState()
            c.translateBy(x:20,y:20); c.rotate(by:degrees * .pi/180); c.translateBy(x:-20,y:-20)
            body()
            c.restoreGState()
        }
        let white = 0xffffff
        switch self {
        case .starmesh:
            // A planet's edge, and three devices held together above it.
            let edge = Path(arcCenter:CGPoint(x:20,y:52),radius:28,startAngle:.pi * 1.22,endAngle:.pi * 1.78,clockwise:true); edge.close()
            fill(edge,0xf08a5c,0xb33a1c)
            c.setLineCap(.round); c.setLineWidth(1.8); c.setStrokeColor(color(0xe7704e))
            c.addLines(between:[CGPoint(x:8,y:18),CGPoint(x:21,y:7),CGPoint(x:33,y:16),CGPoint(x:8,y:18)]); c.strokePath()
            ball(8,18,4.6,0xffc2a0,0xeb5f36); ball(21,7,5.4,0xffd9c2,0xe7704e); ball(33,16,4.6,0xffc2a0,0xeb5f36)
        case .health:
            let heart = Path()
            heart.move(to:CGPoint(x:20,y:36))
            heart.addCurve(to:CGPoint(x:3,y:13),controlPoint1:CGPoint(x:14,y:32),controlPoint2:CGPoint(x:3,y:23))
            heart.addCurve(to:CGPoint(x:20,y:9),controlPoint1:CGPoint(x:3,y:3),controlPoint2:CGPoint(x:14,y:1))
            heart.addCurve(to:CGPoint(x:37,y:13),controlPoint1:CGPoint(x:26,y:1),controlPoint2:CGPoint(x:37,y:3))
            heart.addCurve(to:CGPoint(x:20,y:36),controlPoint1:CGPoint(x:37,y:23),controlPoint2:CGPoint(x:26,y:32))
            fill(heart,0xff9a73,0xe7195b)
            c.setLineJoin(.round); c.setLineCap(.round); c.setLineWidth(2.5)
            c.setStrokeColor(color(white))
            c.addLines(between:[CGPoint(x:9,y:19),CGPoint(x:15,y:19),CGPoint(x:18,y:13),CGPoint(x:22,y:25),CGPoint(x:25,y:19),CGPoint(x:31,y:19)])
            c.strokePath()
        case .files:
            tilt(-13) { box(6,5,23,30,5,0xffc438,0xef550a) }
            tilt(7) {
                box(10,4,23,31,5,0xffde78,0xff7321)
                box(13,9,16,14,2,white,0xfff5cf)
                box(16,12,10,2,1,0xffab1d,0xff7824)
                box(16,17,7,2,1,0xffab1d,0xff7824)
            }
        case .agents:
            ball(27,13,7,0x99ffea,0x00b998)
            box(17,21,21,12,6,0x67f8dc,0x00a696)
            ball(14,12,8,0x88eaff,0x0879f6)
            box(2,21,24,15,7.5,0x63dcff,0x0657ee)
        case .studio:
            for y:CGFloat in [28,23] {
                fill(Path(ovalIn:rect(2,y,36,10)),0xcab4ff,0x5838df)
            }
            BotProfile().avatar(size:40).draw(in:rect(5,0,30,30))
        case .history:
            // Folded speech paper with an inset pair of opening quotes.
            let leaf = Path()
            leaf.move(to:.init(x:4,y:17))
            leaf.addCurve(to:.init(x:20,y:4),controlPoint1:.init(x:4,y:9),controlPoint2:.init(x:10,y:4))
            leaf.addCurve(to:.init(x:37,y:17),controlPoint1:.init(x:31,y:4),controlPoint2:.init(x:37,y:9))
            leaf.addCurve(to:.init(x:19,y:32),controlPoint1:.init(x:37,y:27),controlPoint2:.init(x:30,y:32))
            leaf.addQuadCurve(to:.init(x:6,y:37),controlPoint:.init(x:13,y:37))
            leaf.addQuadCurve(to:.init(x:8,y:27),controlPoint:.init(x:9,y:32))
            leaf.addQuadCurve(to:.init(x:4,y:17),controlPoint:.init(x:4,y:24))
            leaf.close()
            fill(leaf,0x91eeff,0x264ad8)
            for x:CGFloat in [12,21] {
                let quote = Path()
                quote.move(to:.init(x:x,y:20))
                quote.addQuadCurve(to:.init(x:x+6,y:12),controlPoint:.init(x:x,y:14))
                quote.addLine(to:.init(x:x+7,y:14))
                quote.addQuadCurve(to:.init(x:x+3,y:17),controlPoint:.init(x:x+4,y:15))
                quote.addCurve(to:.init(x:x,y:20),controlPoint1:.init(x:x+10,y:16),controlPoint2:.init(x:x+6,y:27))
                fill(quote,white,0xe2f7ff)
            }
        case .plugins:
            tilt(42) {
                for x:CGFloat in [14,23] { box(x,2,3,10,1.5,0xb3c9ef,0x5151bd) }
                box(9,9,22,14,6,0x79ffe1,0x00afa8)
                box(7,8,26,5,2.5,0x94fffa,0x00d8bc)
                box(17,29,6,10,3,0x7e5ebe,0x3224bf)
                box(9,24,22,9,4,0xb295ff,0x5442de)
            }
        case .settings:
            for i in 0..<4 {
                tilt(CGFloat(i)*45) { box(16,2,8,36,2,0xcad7ef,0x536380) }
            }
            ball(20,20,14,0xe2edfc,0x687994)
            ball(20,20,10,0x243653,0xc2d5e7)
            ball(20,20,7,0xcee0fd,0x73829d)
        case .projects:
            box(2,6,16,14,4,0xffbc15,0xef5812)
            box(2,10,35,24,5,0xff9d04,0xff6719)
            box(5,13,29,19,3,white,0xfff2aa)
            box(2,16,36,19,5,0xffed83,0xffab00)
        case .scheduled:
            box(3,6,31,29,7,0xff8190,0xe92c50)
            box(5,14,27,19,4,white,0xffc8b2)
            for x:CGFloat in [11,26] { box(x,3,3,7,1.5,0x97a0c9,0x282c55) }
            for x:CGFloat in [10,16] { for y:CGFloat in [20,26] { ball(x,y,1.8,0xff8a66,0xe41554) } }
            ball(29,28,10,0x7178a8,0x1a2248)
            box(28,21,2,8,1,white,white); box(28,27,6,2,1,white,white)
        case .character:
            BotProfile(character:.heart).avatar(size:40).draw(in:rect(0,3,32,32))
            tilt(32) {
                box(27,5,5,23,2.5,0xffaf74,0xfd3979)
                box(26,21,7,8,2,0xedf6ff,0x8c88b0)
                ball(29.5,32,5,0xff9aba,0xe20063)
            }
        case .prompts:
            // A card with one blank still to fill in, and the pen for it.
            tilt(-9) {
                box(3,5,29,28,6,0xffb08a,0xd9502b)
                box(6,8,23,22,4,white,0xffeadf)
                box(9,12,17,2.5,1.2,0xc9bdb6,0xa99a92)
                box(9,17,6,2.5,1.2,0xc9bdb6,0xa99a92)
                box(17,16,9,4.5,2,0xff9a6b,0xe0562d)
                box(9,22,12,2.5,1.2,0xc9bdb6,0xa99a92)
            }
            tilt(38) {
                box(26,8,6,20,2,0x5b7bff,0x2b3fc4)
                box(26,5,6,4,1.5,0xffd166,0xf29a2e)
                let tip = Path()
                tip.move(to:.init(x:26,y:27.5)); tip.addLine(to:.init(x:32,y:27.5)); tip.addLine(to:.init(x:29,y:34)); tip.close()
                fill(tip,0xffe6c7,0x6b4a2e)
            }
        case .skills:
            tilt(-12) {
                for (y,a,b):(CGFloat,Int,Int) in [(23,0x7395ff,0x3347ee),(14,0xff91b5,0xf13968),(5,0xffda45,0xff7803)] {
                    box(5,y,30,10,4,a,b)
                    box(10,y+2,25,5,2,white,0xffeddb)
                }
            }
        case .vault:
            box(9,2,22,26,11,0xd8eafa,0x425375)
            box(14,7,12,22,6,0x415780,0x93b1cc)
            box(4,14,32,23,7,0x6ff7ca,0x00a674)
            ball(20,25,9,0x007964,0x8dffdf)
            ball(20,25,6,white,0xb7f5e7)
            box(19,20,2,6,1,0x0ca374,0x007565)
        }
    }
}
