import AppKit

// Keep the smaller exports at 1:1, without resampling a larger icon.
let arguments = CommandLine.arguments
let items = Array(arguments.dropFirst(3))
let columns = items.count == 6 ? 3 : items.count
let width = columns * 280
let height = ((items.count + columns - 1) / columns) * 400
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSColor(white: 0.94, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
for (index, title) in items.enumerated() {
    let x = index % columns * 280 + 28
    let y = height - (index / columns + 1) * 400
    let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 19, weight: .medium),
                                                 .foregroundColor: NSColor(white: 0.12, alpha: 1)]
    let text = title.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression) as NSString
    text.draw(at: NSPoint(x: x, y: y + 353), withAttributes: style)
    for (size, dx, dy) in [(224, 0, 111), (60, 0, 28), (32, 88, 42)] {
        let path = "\(arguments[1])/\(title)-\(size).png"
        guard let icon = NSImage(contentsOfFile: path) else { fatalError("Missing export at \(path)") }
        icon.draw(in: NSRect(x: x + dx, y: y + dy, width: size, height: size))
    }
}
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
