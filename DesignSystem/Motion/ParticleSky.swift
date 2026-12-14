import UIKit

/// The expensive dust distribution is generated once, off the main actor.
/// Three independent compositor layers keep the sign-in screen responsive.
final class ParticleSky:UIView {
    private let dust = CALayer(), stars = CALayer(), near = CALayer()
    private static let texture = Task.detached(priority:.userInitiated) { renderDust() }

    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(red:0.009,green:0.018,blue:0.027,alpha:1)
        for plane in [dust,stars,near] { layer.addSublayer(plane) }
        Task { [weak self] in
            let image = await ParticleSky.texture.value
            self?.dust.contents = image
        }
        for (i,plane) in [stars,near].enumerated() {
            plane.contents = UIGraphicsImageRenderer(size:CGSize(width:430,height:930)).image { renderer in
                let context = renderer.cgContext
                var seed = Generator(value:UInt64(137+i))
                for _ in 0..<(i == 0 ? 1600 : 140) {
                    let x = seed.unit(), y = seed.unit()
                    let band = y - 0.27 - x * 0.27
                    let brightness = seed.unit() * (0.42 + 0.55 * exp(-band*band*30))
                    let r = i == 0 ? seed.unit()*0.55 : 0.36+seed.unit()*0.74
                    if i == 1 { context.setShadow(offset:.zero,blur:4,color:UIColor.white.cgColor) }
                    context.setFillColor(UIColor(white:1,alpha:brightness).cgColor)
                    context.fillEllipse(in:CGRect(x:x*430,y:y*930,width:2*r,height:2*r))
                }
            }.cgImage
        }
        for event in [UIAccessibility.reduceMotionStatusDidChangeNotification,UIApplication.didBecomeActiveNotification,UIApplication.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(animateSky),name:event,object:nil)
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func didMoveToWindow() { super.didMoveToWindow(); animateSky() }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for plane in [dust,stars,near] { plane.frame = bounds.insetBy(dx:-40,dy:-28) }
        CATransaction.commit()
    }
    @objc private func animateSky() {
        for (i,plane) in [dust,stars,near].enumerated() {
            plane.removeAllAnimations()
            guard window != nil, !UIAccessibility.isReduceMotionEnabled,UIApplication.shared.applicationState != .background else { continue }
            let drift = CABasicAnimation(keyPath:"transform.translation")
            let d = CGFloat([10,-20,34][i])
            drift.fromValue = NSValue(cgSize:CGSize(width:-d,height:d*0.5))
            drift.toValue = NSValue(cgSize:CGSize(width:d,height:-d*0.5))
            drift.autoreverses = true; drift.duration = [19,15,12][i]
            drift.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            drift.repeatCount = .infinity; plane.add(drift,forKey:"drift")
            if i == 2 {
                let light = CABasicAnimation(keyPath:"opacity")
                light.fromValue = 0.43; light.toValue = 1; light.duration = 3.4
                light.repeatCount = .infinity; light.autoreverses = true
                plane.add(light,forKey:"shimmer")
            }
        }
    }
    private struct Generator {
        var value:UInt64
        nonisolated mutating func unit() -> Double {
            value = value &* 6364136223846793005 &+ 1442695040888963407
            return Double(value >> 32)/4294967296
        }
    }
    nonisolated private static func renderDust() -> CGImage? {
        let w = 1160, h = 2000
        var pixels = [UInt8](repeating:0,count:w*h)
        var seed = Generator(value:9216)
        for x in 0..<w {
            let u = Double(x)/Double(w)
            let ridge = 0.28 + 0.27*u + 0.024*sin(u*9) - 0.012*sin(u*16)
            let fold = 0.29 + 0.33*u + 0.025*cos(u*13)
            let width = 0.025 + 0.011*cos(u*13)
            for y in 270..<1620 {
                let v = Double(y)/Double(h)
                let warp = 0.003*sin(u*41+v*18)+0.004*cos(55*v-17*u)+0.001*sin(u*117-v*41)
                let a = (v-ridge+warp)/width, b = (v-fold+warp*2)/0.022
                let c = (v-0.46-0.115*u)/0.17
                let cloud = (28+12*sin(19*u+v*13)+7*cos(u*38-v*26))*exp(-c*c)
                let light = cloud + (58+36*u)*exp(-a*a*0.44) + 38*exp(-b*b*0.6) + 24*exp(-a*a*0.04)
                let z = seed.unit()
                pixels[y*w+x] = UInt8(min(255,light*(0.63+0.45*z+2.6*pow(z,24))))
            }
        }
        guard let data = CGDataProvider(data:Data(pixels) as CFData) else { return nil }
        return CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:[],provider:data,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}
