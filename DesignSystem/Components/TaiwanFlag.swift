import UIKit

extension NSAttributedString.Key {
    static let flagSource = NSAttributedString.Key("xythera.flagSource")
}

/// Draw at a fixed 3:2 aspect ratio independently of the installed emoji font.
/// Only presentation strings get attachments. The stored message stays Unicode.
@MainActor enum TaiwanFlag {
    static let symbol: Character = "🇹🇼"
    static let image: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: format).image { renderer in
            let context = renderer.cgContext
            let blue = UIColor(red: 0, green: 0, blue: 149/255, alpha: 1)
            UIColor(red: 254/255, green: 0, blue: 0, alpha: 1).setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
            blue.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
            context.translateBy(x: 30, y: 20)
            UIColor.white.setFill()
            for _ in 0..<12 {
                context.move(to: CGPoint(x: 0, y: -15))
                context.addLine(to: CGPoint(x: -4.02, y: 0))
                context.addLine(to: CGPoint(x: 4.02, y: 0))
                context.fillPath()
                context.rotate(by: .pi / 6)
            }
            blue.setFill()
            context.fillEllipse(in: CGRect(x: -8.5, y: -8.5, width: 17, height: 17))
            UIColor.white.setFill()
            context.fillEllipse(in: CGRect(x: -7.5, y: -7.5, width: 15, height: 15))
        }
    }()

    static func render(_ input: NSAttributedString, font: UIFont) -> NSAttributedString {
        let source = input.string
        guard source.contains(symbol) else { return input }
        let result = NSMutableAttributedString(attributedString: input)
        var ranges: [NSRange] = []
        for index in source.indices where source[index] == symbol {
            ranges.append(NSRange(index...index, in: source))
        }
        for range in ranges.reversed() {
            var attrs = input.attributes(at: range.location, effectiveRange: nil)
            let type = attrs[.font] as? UIFont ?? font
            let flag = NSTextAttachment()
            flag.image = image
            let height = type.pointSize * 0.88
            flag.bounds = CGRect(x: 0, y: (type.capHeight - height) / 2, width: 1.5 * height, height: height)
            attrs[.flagSource] = String(symbol)
            attrs[.attachment] = flag
            result.replaceCharacters(in: range, with: NSAttributedString(string: "\u{fffc}", attributes: attrs))
        }
        return result
    }

    /// False on phones whose emoji font leaves this flag out. A drawn flag is mostly red; an empty box or two letters are not.
    static let drawable: Bool = {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        UIGraphicsPushContext(context)
        (String(symbol) as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 22), .foregroundColor: UIColor.black])
        UIGraphicsPopContext()
        let red = stride(from: 0, to: pixels.count, by: 4).count { pixels[$0] > 140 && pixels[$0 + 1] < 90 && pixels[$0 + 2] < 90 }
        return red > side * side / 14
    }()

    /// Puts the drawn flag in only where the phone has none of its own.
    static func mend(_ label: UILabel) { if !drawable { apply(to: label) } }

    static func apply(to label: UILabel) {
        guard let input = label.attributedText, input.string.contains(symbol) else { return }
        label.attributedText = render(input, font: label.font)
        label.accessibilityLabel = input.string
    }
}
