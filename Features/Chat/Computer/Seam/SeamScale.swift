import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// How large the programs of a computer are shown. A hundred percent is one of their points on one of ours.
struct SeamScale:Equatable {
    /// Nothing means that it follows the size of text the person chose for the device.
    var percent:Int?
    static let steps = [100,125,150,175,200], range = 60...300

    /// What the computer multiplies everything with. It only knows whole numbers, the rest is done when the picture is shown.
    static func whole(_ percent:Int) -> Int { percent >= 150 ? 3 : 2 }
    /// Pixels of the computer in one point here.
    static func each(_ percent:Int,whole:Int) -> CGFloat { CGFloat(whole) * 100 / CGFloat(max(range.lowerBound,min(range.upperBound,percent))) }

    #if canImport(UIKit)
    @MainActor static func natural(_ traits:UITraitCollection) -> Int {
        let share = UIFontMetrics(forTextStyle:.body).scaledValue(for:100,compatibleWith:traits)
        return max(90,min(200,Int((share / 5).rounded()) * 5))
    }
    @MainActor func now(_ traits:UITraitCollection) -> Int { percent ?? Self.natural(traits) }
    #endif

    // MARK: What is remembered, for a computer and for single programs of it

    private static func key(_ computer:UUID?,_ program:String?) -> String { "computer.scale." + (computer?.uuidString ?? "all") + (program.map { "|" + $0 } ?? "") }
    static func load(_ computer:UUID?,_ program:String? = nil,_ store:UserDefaults = .standard) -> SeamScale {
        if let kept = store.object(forKey:key(computer,program)) as? Int { return SeamScale(percent:min(range.upperBound,max(range.lowerBound,kept))) }
        // An earlier version only knew three sizes for everything.
        if program == nil { switch store.string(forKey:"computer.seam.size") { case "large": return SeamScale(percent:125); case "small": return SeamScale(percent:80); default: break } }
        return SeamScale()
    }
    func save(_ computer:UUID?,_ program:String? = nil,_ store:UserDefaults = .standard) { store.set(percent,forKey:Self.key(computer,program)) }
}

/// Resolution is in guest pixels. Only the guest's own scale and this window's zoom affect its size in points.
struct SeamMeasure:Equatable,Sendable {
    let guestPixels:CGSize, guestWhole:Int, host:CGFloat, zoom:CGFloat
    init(guestPixels:CGSize,guestWhole:Int,host:CGFloat,zoom:CGFloat) {
        precondition(guestWhole > 0 && host.isFinite && host > 0 && zoom.isFinite && zoom > 0)
        self.guestPixels = guestPixels; self.guestWhole = guestWhole; self.host = host; self.zoom = zoom
    }
    init(guestPixels:CGSize,guestWhole:Int,host:CGFloat,zoom:Int) {
        self.init(guestPixels:guestPixels,guestWhole:guestWhole,host:host,zoom:CGFloat(zoom))
    }

    var each:CGFloat { CGFloat(guestWhole) * 100 / zoom }
    var size:CGSize { points(guestPixels) }
    func points(_ pixels:CGSize) -> CGSize { CGSize(width:pixels.width / each,height:pixels.height / each) }
    func pixels(_ points:CGSize) -> CGSize { CGSize(width:points.width * each,height:points.height * each) }
    func points(_ pixels:CGPoint) -> CGPoint { CGPoint(x:pixels.x / each,y:pixels.y / each) }
    func pixels(_ points:CGPoint) -> CGPoint { CGPoint(x:points.x * each,y:points.y * each) }

    var exact:Bool {
        let ratio = host / each
        return ratio.rounded() >= 1 && abs(ratio - ratio.rounded()) < 1e-9
    }
    /// At 3x a 2x guest can be exact at 66 2/3 percent. Rounding to a whole percent would blur it.
    func nearestCrisp(_ percent:CGFloat) -> CGFloat {
        let step = 100 * CGFloat(guestWhole) / host
        let first = max(1,(CGFloat(SeamScale.range.lowerBound) / step).rounded(.up))
        let last = (CGFloat(SeamScale.range.upperBound) / step).rounded(.down)
        return max(first,min(last,(percent / step).rounded())) * step
    }
    func nearestCrisp(_ percent:Int) -> CGFloat { nearestCrisp(CGFloat(percent)) }
}

/// Measure the window, not the device. Pass the previous choice during a live resize.
enum SeamDensity {
    typealias Density = ControlTaste.Density
    struct Metrics:Equatable,Sendable {
        let density:Density, rowHeight:CGFloat, iconSize:CGFloat, padding:CGFloat, gap:CGFloat, fontStep:CGFloat, touch:CGFloat
    }

    /// textScale is the Dynamic Type body size relative to its standard size.
    static func choose(_ size:CGSize,textScale:CGFloat = 1,pointer:Bool = false,previous:Density? = nil) -> Density {
        let scale = max(1,textScale), w = size.width / scale, h = size.height / scale
        let small:CGFloat = previous == .compact ? 16 : previous == nil ? 0 : -16
        let large:CGFloat = previous == .expanded ? -24 : previous == nil ? 0 : 24
        if w < 420 + small || h < (pointer ? 260 : 300) + small { return .compact }
        if w >= (pointer ? 960 : 1000) + large && h >= (pointer ? 460 : 520) + large { return .expanded }
        return .regular
    }

    static func metrics(_ density:Density,taste:ControlTaste = ControlTaste()) -> Metrics {
        let touch = max(44,CGFloat(taste.touch))
        func make(_ row:CGFloat,_ icon:CGFloat,_ padding:CGFloat,_ gap:CGFloat,_ step:CGFloat) -> Metrics {
            Metrics(density:density,rowHeight:max(touch,row),iconSize:icon,padding:padding,gap:gap,fontStep:step,touch:touch)
        }
        switch density {
        case .compact: return make(44,18,10,6,-1)
        case .regular: return make(48,20,14,8,0)
        case .expanded: return make(56,24,20,12,1)
        }
    }

    static func metrics(for size:CGSize,taste:ControlTaste = ControlTaste(),textScale:CGFloat = 1,pointer:Bool = false,previous:Density? = nil) -> Metrics {
        let density = taste.density ?? choose(size,textScale:textScale,pointer:pointer,previous:previous)
        return metrics(density,taste:taste)
    }
}
