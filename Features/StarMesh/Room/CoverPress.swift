import CoreGraphics
import CryptoKit
import Foundation
import Metal
import simd

/// The recipe of one cover, read from the checksum of what is inside. Bookbinders cover boards with marbled paper, and no two
/// sheets ever come out the same. Here the checksum decides which inks fall where and how the comb is drawn, so the same
/// contents have the same cover on every device, and other contents have another.
struct CoverRecipe:Equatable,Sendable {
    /// The families of patterns that marblers know.
    enum Style:Int,CaseIterable,Sendable { case stone, comeAndGo, nonpareil, bouquet, curl, spanish, feather, floating }
    struct Move:Equatable,Sendable { var a = SIMD4<Float>.zero, b = SIMD4<Float>.zero }
    let sum:Data, style:Style, inks:[SIMD3<Float>], moves:[Move], shade:Float, light:SIMD4<Float>
    /// The darkest ink, for the cloth of the spine and the letters.
    let deep:SIMD3<Float>
    /// Whether the label is printed light on dark.
    let reversed:Bool

    /// Every half byte of the checksum as the length of one stroke, 0 to 15. This rule alone already tells any two apart.
    var strokes:[Int] { sum.flatMap { [Int($0 >> 4),Int($0 & 15)] } }

    init(_ sum:Data) {
        self.sum = sum
        var dice = Dice(sum)
        let style = Style.allCases[dice.pick(Style.allCases.count)], tones = Self.palettes[dice.pick(Self.palettes.count)]
        let turn = dice.span(-0.16,0.16), depth = dice.span(0.94,1.05)
        var inks = tones.map { Self.turned(Self.rgb($0),turn) * depth }
        // Which ink leads changes the look as much as the colours do.
        let lead = 1 + dice.pick(inks.count - 1); inks.swapAt(1,lead)
        self.style = style; self.inks = inks.map { simd_clamp($0,SIMD3(repeating:0),SIMD3(repeating:1)) }
        deep = self.inks.min { Self.light($0) < Self.light($1) }!
        reversed = dice.pick(3) == 0
        moves = Self.moves(style,inks.count,&dice)
        shade = style == .spanish ? dice.span(0.10,0.17) : 0.018
        light = SIMD4(dice.span(0.5,1.2),dice.span(20,34),dice.span(3,7),dice.span(0,6.28))
    }

    // MARK: The moves

    private static func moves(_ style:Style,_ inks:Int,_ dice:inout Dice) -> [Move] {
        var all:[Move] = []
        func drop(_ x:Float,_ y:Float,_ r:Float,_ ink:Int) { all.append(.init(a:[0,x,y,0],b:[r,Float(ink),0,0])) }
        func comb(_ angle:Float,_ gap:Float,_ pull:Float,_ off:Float,soft:Float,both:Bool = false) { all.append(.init(a:[1,angle,gap,pull],b:[off,soft,both ? 1 : 0,0])) }
        func wave(_ angle:Float,_ long:Float,_ high:Float,_ phase:Float) { all.append(.init(a:[2,angle,long,high],b:[phase,0,0,0])) }
        let quarter = Float.pi / 2
        /// Inks thrown from the brush, each colour over the last, the late drops smaller.
        func throwInks(_ count:Int,_ large:Float,_ small:Float) {
            for n in 0..<count { let late = Float(n) / Float(count), ink = 1 + (n * (inks - 1) / count + (dice.pick(4) == 0 ? dice.pick(inks) : 0)) % (inks - 1)
                drop(dice.span(-0.15,1.15),dice.span(-0.15,1.6),(large + (small - large) * late) * dice.span(0.6,1.35),dice.pick(9) == 0 ? 0 : ink) }
        }
        switch style {
        case .stone:
            throwInks(120,0.17,0.06); for _ in 0..<34 { drop(dice.span(0,1),dice.span(0,1.46),dice.span(0.008,0.026),dice.pick(inks)) }
            if dice.pick(2) == 0 { wave(dice.span(0,6.28),dice.span(0.7,1.2),dice.span(0.02,0.06),dice.span(0,6.28)) }
        case .comeAndGo:
            throwInks(58,0.17,0.07); let tilt = dice.span(-0.12,0.12)
            comb(tilt,dice.span(0.16,0.26),dice.span(0.30,0.48),dice.span(0,1),soft:dice.span(0.03,0.06),both:true)
        case .nonpareil:
            throwInks(56,0.17,0.07); let tilt = dice.span(-0.05,0.05)
            comb(tilt,0.15,dice.span(0.4,0.6),dice.span(0,1),soft:0.05,both:true); comb(quarter + tilt,dice.span(0.055,0.10),dice.span(0.14,0.22),dice.span(0,1),soft:0.014)
        case .bouquet:
            throwInks(56,0.17,0.07); comb(0,0.15,dice.span(0.4,0.6),dice.span(0,1),soft:0.05,both:true); comb(quarter,dice.span(0.045,0.065),0.16,dice.span(0,1),soft:0.012)
            let gap = dice.span(0.22,0.34); wave(0,gap * 1.5,gap * 0.34,dice.span(0,6.28)); comb(-quarter,gap,dice.span(0.16,0.26),dice.span(0,1),soft:0.035); wave(0,gap * 1.5,-gap * 0.26,dice.span(0,6.28))
        case .curl:
            throwInks(56,0.17,0.07); comb(0,0.15,dice.span(0.4,0.6),dice.span(0,1),soft:0.05,both:true); comb(quarter,dice.span(0.06,0.09),0.18,dice.span(0,1),soft:0.013)
            let cell = dice.span(0.25,0.40); all.append(.init(a:[3,cell,cell * dice.span(0.9,1.15),dice.span(4.2,7.0) * (dice.pick(2) == 0 ? 1 : -1)],b:[cell * 0.52,dice.span(0,1),dice.span(0,1),0]))
        case .spanish:
            throwInks(130,0.16,0.055); wave(dice.span(0,6.28),dice.span(0.4,0.8),dice.span(0.015,0.04),dice.span(0,6.28))
        case .feather:
            throwInks(56,0.17,0.07); comb(quarter,0.13,dice.span(0.4,0.6),dice.span(0,1),soft:0.05,both:true); comb(0,dice.span(0.07,0.10),dice.span(0.12,0.18),dice.span(0,1),soft:0.016)
            comb(quarter,dice.span(0.20,0.34),dice.span(0.14,0.24),dice.span(0,1),soft:0.05,both:true)
        case .floating:
            // Two inks set down in turn at the same places, then a breath over the water.
            let seats = (0..<(3 + dice.pick(3))).map { _ in SIMD2(dice.span(0.0,1.0),dice.span(0.05,1.4)) }
            for n in 0..<(seats.count * 22) { let seat = seats[n % seats.count], ring = n / seats.count; drop(seat.x + dice.span(-0.012,0.012),seat.y + dice.span(-0.012,0.012),dice.span(0.055,0.095),ring % 2 == 1 ? 0 : 1 + (ring / 2) % (dice.pick(5) == 0 ? inks - 1 : 2)) }
            for _ in 0..<3 { wave(dice.span(0,6.28),dice.span(0.5,1.3),dice.span(0.03,0.09),dice.span(0,6.28)) }
            for _ in 0..<(2 + dice.pick(3)) { all.append(.init(a:[4,dice.span(0,1),dice.span(0,1.46),dice.span(-1.7,1.7)],b:[dice.span(0.16,0.38),0,0,0])) }
        }
        return all
    }

    // MARK: Inks

    /// The paper or size first, then four inks that were mixed to go together.
    private static let palettes:[[UInt32]] = [
        [0xF0E6D2,0x1F3A5F,0xA63D2F,0xD9A441,0x2F5D50],[0xE9E4D6,0x14284B,0x2F5C8A,0x8FB3C9,0xC8A45A],[0xF3EAD7,0x7A1F2B,0xC4572E,0xE4B363,0x25424F],
        [0xF1EAD6,0x0E3A44,0x12777A,0x5DB8A8,0xDDB95B],[0xF6E9E4,0xB5496B,0xE39A9E,0x5B2A45,0xD9B26A],[0xEEEBDC,0x3F5235,0x7F8F4E,0xC9B458,0x8A4B2A],
        [0x1B1917,0xC79A3F,0xF2E3BF,0x8A2E26,0x4F6168],[0xECE8F0,0x43376F,0x8C7FB5,0xC9B9DC,0xE0A458],[0xF4EFE4,0x1E4DA1,0xE8643C,0xF2B7A0,0x102542],
        [0xF4F1EA,0x1D1D20,0x5C6068,0xA7ABAF,0xB5402F],[0xE6EFEA,0x0B4F6C,0x2D93AD,0xF2C57C,0xDD6E42],[0xEFE6DA,0x5A1E3A,0x96415A,0xA39B4B,0x2C3B33],
        [0x14233A,0xE9DFC4,0x3E7CB1,0xD8A03D,0x9FC2CC],[0xF2EFE6,0x006D5B,0xE2A93B,0x0F3B57,0xDE7A5E],[0xFAF1DE,0xCF3A2B,0x20334F,0xF0B23E,0x7FA7A0],[0xE8E1D2,0x6A3B1F,0xB9793F,0xE3C08B,0x37474A]
    ]
    private static func rgb(_ c:UInt32) -> SIMD3<Float> { SIMD3(Float(c >> 16),Float(c >> 8 & 255),Float(c & 255)) / 255 }
    static func light(_ c:SIMD3<Float>) -> Float { c.x * 0.299 + c.y * 0.587 + c.z * 0.114 }
    /// The hue a little further round, with the brightness kept.
    private static func turned(_ c:SIMD3<Float>,_ by:Float) -> SIMD3<Float> {
        let y = light(c), i = 0.596 * c.x - 0.274 * c.y - 0.322 * c.z, q = 0.211 * c.x - 0.523 * c.y + 0.312 * c.z, k = cos(by), n = sin(by), a = i * k - q * n, b = i * n + q * k
        return SIMD3(y + 0.956 * a + 0.621 * b,y - 0.272 * a - 0.647 * b,y - 1.106 * a + 1.703 * b)
    }
    /// Numbers that follow from the checksum and from nothing else.
    private struct Dice {
        private let sum:Data
        private var pool:[UInt8] = [], page:UInt32 = 0
        init(_ sum:Data) { self.sum = sum }
        private mutating func raw() -> UInt32 {
            if pool.count < 4 { pool = Array(SHA256.hash(data:Data("cover 1".utf8) + withUnsafeBytes(of:page.littleEndian) { Data($0) } + sum)); page += 1 }
            defer { pool.removeLast(4) }; return pool.suffix(4).reduce(0) { $0 << 8 | UInt32($1) }
        }
        mutating func pick(_ n:Int) -> Int { Int(raw() % UInt32(n)) }
        mutating func span(_ a:Float,_ b:Float) -> Float { a + (b - a) * Float(raw() >> 8) / 16_777_216 }
    }
}

/// Prints the sheets. Each is made once and kept while there is room.
final class CoverPress:@unchecked Sendable {
    static let shared = CoverPress()
    private struct Sheet { var inks:(SIMD4<Float>,SIMD4<Float>,SIMD4<Float>,SIMD4<Float>,SIMD4<Float>,SIMD4<Float>,SIMD4<Float>,SIMD4<Float>), span:SIMD2<Float>, count:Float, shade:Float, light:SIMD4<Float> }
    private final class Print { let image:CGImage; init(_ image:CGImage) { self.image = image } }
    private let made = NSCache<NSString,Print>()
    private let queue:MTLCommandQueue?, line:MTLComputePipelineState?
    init(library:MTLLibrary? = nil) {
        let device = library?.device ?? MTLCreateSystemDefaultDevice(), book = library ?? device?.makeDefaultLibrary()
        queue = device?.makeCommandQueue(); line = book?.makeFunction(name:"marbleSheet").flatMap { try? device?.makeComputePipelineState(function:$0) }
        made.countLimit = 160
    }
    private func key(_ sum:Data,_ wide:Int,_ tall:Int) -> NSString { "\(sum.map { String(format:"%02x",$0) }.joined()) \(wide) \(tall)" as NSString }
    func ready(_ sum:Data,_ wide:Int,_ tall:Int) -> CGImage? { made.object(forKey:key(sum,wide,tall))?.image }
    func print(_ sum:Data,_ wide:Int,_ tall:Int) async -> CGImage? {
        if let old = ready(sum,wide,tall) { return old }
        guard let image = await sheet(CoverRecipe(sum),wide,tall) else { return nil }
        made.setObject(.init(image),forKey:key(sum,wide,tall)); return image
    }
    private func sheet(_ one:CoverRecipe,_ wide:Int,_ tall:Int) async -> CGImage? {
        guard let queue, let line, wide > 0, tall > 0 else { return nil }
        let look = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:wide,height:tall,mipmapped:false); look.usage = [.shaderWrite]; look.storageMode = .shared
        guard let paper = queue.device.makeTexture(descriptor:look), let order = queue.makeCommandBuffer(), let hand = order.makeComputeCommandEncoder() else { return nil }
        func ink(_ n:Int) -> SIMD4<Float> { n < one.inks.count ? SIMD4(one.inks[n],1) : SIMD4(0,0,0,1) }
        var sheet = Sheet(inks:(ink(0),ink(1),ink(2),ink(3),ink(4),ink(5),ink(6),ink(7)),span:[1,Float(tall) / Float(wide)],count:Float(one.moves.count),shade:one.shade,light:one.light)
        guard let moves = queue.device.makeBuffer(bytes:one.moves,length:MemoryLayout<CoverRecipe.Move>.stride * one.moves.count) else { return nil }
        hand.setComputePipelineState(line); hand.setTexture(paper,index:0); hand.setBuffer(moves,offset:0,index:0); hand.setBytes(&sheet,length:MemoryLayout<Sheet>.stride,index:1)
        let wideGroup = line.threadExecutionWidth, group = MTLSize(width:wideGroup,height:max(1,line.maxTotalThreadsPerThreadgroup / wideGroup),depth:1)
        hand.dispatchThreadgroups(MTLSize(width:(wide + group.width - 1) / group.width,height:(tall + group.height - 1) / group.height,depth:1),threadsPerThreadgroup:group); hand.endEncoding()
        await withCheckedContinuation { (next:CheckedContinuation<Void,Never>) in order.addCompletedHandler { _ in next.resume() }; order.commit() }
        guard order.status == .completed else { return nil }
        var bytes = [UInt8](repeating:0,count:wide * tall * 4)
        paper.getBytes(&bytes,bytesPerRow:wide * 4,from:MTLRegionMake2D(0,0,wide,tall),mipmapLevel:0)
        guard let data = CGDataProvider(data:Data(bytes) as CFData), let space = CGColorSpace(name:CGColorSpace.sRGB) else { return nil }
        return CGImage(width:wide,height:tall,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:wide * 4,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:data,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}
