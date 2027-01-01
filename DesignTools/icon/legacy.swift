import AppKit

// Flatten the same Icon Composer sources for the unmasked 1024 px legacy asset catalog.
// Run from the repository root.
struct Icon: Decodable {
    struct Fill: Decodable {
        let stops: [String]
        enum CodingKeys: String, CodingKey { case solid, gradient = "linear-gradient" }
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            stops = try box.decodeIfPresent([String].self, forKey: .gradient) ?? [box.decode(String.self, forKey: .solid)]
        }
    }
    struct Group: Decodable {
        struct Layer: Decodable {
            let image: String
            let opacity: Double?
            enum CodingKeys: String, CodingKey { case image = "image-name", opacity }
        }
        let layers: [Layer]
    }
    let fill: Fill
    let groups: [Group]
}
let package = URL(fileURLWithPath: "Resources/Assets/TideMark.icon", isDirectory: true)
let icon = try JSONDecoder().decode(Icon.self, from: Data(contentsOf: package.appendingPathComponent("icon.json")))
let colors = icon.fill.stops.map { stop -> NSColor in
    let rgb = stop.split(separator: ":")[1].split(separator: ",").compactMap { Double($0) }
    return NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
let bounds = NSRect(x: 0, y: 0, width: 1024, height: 1024)
let shade = CGGradient(colorsSpace: space, colors: [colors[0].cgColor, colors[colors.count - 1].cgColor] as CFArray, locations: [0, 1])!
context.drawLinearGradient(shade, start: CGPoint(x: 0, y: 1024), end: .zero, options: [])
for layer in icon.groups.reversed().flatMap({ $0.layers.reversed() }) {
    let file = package.appendingPathComponent("Assets/\(layer.image)")
    guard let vector = NSImage(contentsOf: file) else { fatalError("Missing layer at \(file)") }
    vector.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: layer.opacity ?? 1)
}
let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
let output = URL(fileURLWithPath: "Resources/Assets/Assets.xcassets/AppIcon.appiconset/Veloxity.png")
try bitmap.representation(using: .png, properties: [:])!.write(to: output)
