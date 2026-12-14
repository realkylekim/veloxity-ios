import AppKit

// Flatten the same Icon Composer sources for the unmasked 1024 px legacy asset catalog.
struct Icon: Decodable {
    struct Fill: Decodable { let solid: String }
    struct Group: Decodable {
        struct Layer: Decodable {
            let image: String
            enum CodingKeys: String, CodingKey { case image = "image-name" }
        }
        let layers: [Layer]
    }
    let fill: Fill
    let groups: [Group]
}
let package = URL(fileURLWithPath: "Chat/TideMark.icon", isDirectory: true)
let metadata = try Data(contentsOf: package.appendingPathComponent("icon.json"))
let icon = try JSONDecoder().decode(Icon.self, from: metadata)
let rgb = icon.fill.solid.split(separator: ":")[1].split(separator: ",").compactMap { Double($0) }
let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
let bounds = NSRect(x: 0, y: 0, width: 1024, height: 1024)
NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1).setFill()
bounds.fill()
for layer in icon.groups.reversed().flatMap({ $0.layers.reversed() }) {
    let file = package.appendingPathComponent("Assets/\(layer.image)")
    guard let vector = NSImage(contentsOf: file) else { fatalError("Missing layer at \(file)") }
    vector.draw(in: bounds)
}
let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
let output = URL(fileURLWithPath: "Chat/Assets.xcassets/AppIcon.appiconset/Veloxity.png")
try bitmap.representation(using: .png, properties: [:])!.write(to: output)
