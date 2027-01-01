import CoreImage.CIFilterBuiltins
import CoreMotion
import PassKit
import SwiftUI

/// The card of this device, in metal. Its front carries only a name. Turned over it stands upright and shows the code, and
/// whoever scans that knows for certain that it belongs to the person holding it.
struct MeshCardPage:View {
    @State private var hub = StarMesh.shared.hub
    @State private var hand = CardHand()
    @State private var back = false
    @State private var here = false
    @State private var copied = false
    @State private var wide:CGFloat = 372
    @State private var touch = MeshTouch()
    @State private var wallet = false
    @State private var agreeing = false
    @State private var making = false
    @State private var pass:PKPass?
    @State private var trouble = ""
    @Environment(\.meshWay) private var way
    @Environment(\.accessibilityReduceMotion) private var still
    var body:some View {
        ScrollView {
            VStack(spacing:0) {
                CardTurn(part:back ? 1 : 0,room:wide,lean:hand.lean,light:hand.light,front:{ front },back:{ rear })
                    .rotation3DEffect(.degrees(here || still ? 0 : -64),axis:(x:0.25,y:1,z:0),perspective:0.5)
                    .gesture(DragGesture(minimumDistance:6).onChanged { hand.pull($0.translation) }.onEnded { _ in withAnimation(.spring(response:0.6,dampingFraction:0.55)) { hand.rest() } })
                    .shadow(color:Color(CardColours.tint(hub.me)).opacity(glow * 0.9),radius:10 + 46 * glow).scaleEffect(1 + 0.035 * glow).animation(.easeOut(duration:0.25),value:glow)
                    .onTapGesture { turn() }
                    .accessibilityElement(children:.ignore).accessibilityLabel(hub.name + ", " + meshText("My card")).accessibilityAddTraits(.isButton).accessibilityHint(meshText("Turns the card over"))
                    .padding(.top,back ? 4 : 56)
                if case .compare(let card,_,let digits) = touch.phase { compare(card,digits).transition(.move(edge:.bottom).combined(with:.opacity)) } else {
                VStack(spacing:8) {
                    Text(touch.phase == .refused ? meshText("The numbers were different, so the card was not added. Try again.") : back ? meshText("Let someone next to you scan this. Then you both know that nobody is in between.") : MeshTouch.can && hub.running ? meshText("Hold your phone against a friend’s. When both of you have this page open, your cards change hands.") : met.isEmpty ? meshText("Each person you check face to face adds a colour to your card.") : met.count == 1 ? meshText("1 person you checked face to face gave your card a colour.") : meshText("%lld people you checked face to face gave your card its colours.",met.count)).font(.face(.subheadline)).foregroundStyle(Night.soft).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true).contentTransition(.opacity)
                }.padding(.horizontal,24).padding(.top,back ? 22 : 44)
                VStack(spacing:12) {
                    NightButton(title:back ? meshText("Show the front") : meshText("Show my code"),quiet:back) { turn() }
                    HStack(spacing:12) {
                        press("viewfinder",meshText("Scan a card")) { way.go(.scan) }
                        press(copied ? "checkmark" : "doc.on.doc",copied ? meshText("Copied") : meshText("Copy my card")) {
                            UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic:hub.pass]],options:[.expirationDate:Date() + 600]); TouchFeedback.shared.play(.copy); copied = true; Task { try? await Task.sleep(for:.seconds(2)); copied = false }
                        }
                    }
                    if MeshSticker.can { press("sensor",meshText("Put my card on an NFC tag")) { MeshSticker.write(hub.pass) { TouchFeedback.shared.play(.success) } } }
                    if wallet { AddPassToWalletButton { agreeing = true }.addPassToWalletButtonStyle(.blackOutline).frame(height:52).clipShape(Capsule()).opacity(making ? 0.5 : 1).disabled(making) }
                    if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(.red).multilineTextAlignment(.center) }
                }.padding(.top,back ? 20 : 34)
                }
            }.onGeometryChange(for:CGFloat.self) { $0.size.width } action:{ wide = $0 }.padding(.horizontal,22).padding(.bottom,36).frame(maxWidth:430).frame(maxWidth:.infinity)
        }
        .scrollBounceBehavior(.basedOnSize).safeAreaBar(edge:.top,spacing:0) { MeshBar(title:meshText("My card")) }.modifier(MeshDrift())
        .onAppear { if !still { hand.start() }; withAnimation(still ? nil : .spring(response:0.95,dampingFraction:0.72)) { here = true }; touch.again(); touch.start(hub) }.onDisappear { hand.stop(); touch.stop() }
        .animation(.snappy(duration:0.35),value:touch.phase == .refused || glow == 1)
        .task { wallet = await MeshWallet.ready() }
        .confirmationDialog(meshText("To make the pass, the name and the code on this card are sent to Veloxity once. They are not kept."),isPresented:$agreeing,titleVisibility:.visible) { Button(meshText("Make the pass")) { make() } }
        .sheet(item:$pass) { pass in WalletPage(pass:pass) { self.pass = nil } }
    }
    private var glow:Double { if case .near(let part) = touch.phase { part } else if case .compare = touch.phase { 1 } else { 0 } }
    private func compare(_ card:MeshCard,_ digits:String) -> some View {
        VStack(spacing:16) {
            Text(card.name.isEmpty ? String(card.id.prefix(8)) : card.name).font(.face(.title2,.semibold)).lineLimit(1)
            Text(verbatim:digits.map(String.init).joined(separator:" ")).font(.face(size:52,weight:.medium)).monospacedDigit().foregroundStyle(Night.warm).accessibilityLabel(digits)
            Text(meshText("Do both phones show this number?")).font(.face(.subheadline)).foregroundStyle(Night.soft).multilineTextAlignment(.center)
            HStack(spacing:12) {
                NightButton(title:meshText("No"),quiet:true) { withAnimation(.snappy(duration:0.3)) { _ = touch.answer(false) } }
                NightButton(title:meshText("Yes, the same")) { if let id = touch.answer(true) { TouchFeedback.shared.play(.success); way.go(.person(id)) } }
            }
        }.padding(.top,34)
    }
    private func make() {
        making = true; trouble = ""
        Task { defer { making = false }; do { pass = try await MeshWallet.pass(hub.name,hub.pass,groups) } catch { trouble = meshText("The pass could not be made. Try again later.") } }
    }
    private func turn() { TouchFeedback.shared.play(.confirm); withAnimation(still ? nil : .spring(response:0.78,dampingFraction:0.84)) { back.toggle() } }
    private func press(_ icon:String,_ title:String,_ action:@escaping ()->Void) -> some View {
        Button(action:action) { HStack(spacing:9) { Mark(name:icon,size:18); Text(title).font(.face(.subheadline,.semibold)).lineLimit(1).minimumScaleFactor(0.8) }.frame(maxWidth:.infinity,minHeight:52).contentShape(Capsule()) }.buttonStyle(NightPress()).modifier(GlassShape(shape:Capsule()))
    }
    private var met:[String] { hub.people.values.filter { $0.trust == .verified }.map(\.id).sorted() }
    private var front:some View {
        CardMetal(pools:CardColours.pools(hub.keys.me.name,met),tilt:hand.light) {
            ZStack {
                Mark(name:"starmesh",size:64).modifier(Etched()).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                Text(hub.name).font(.face(size:35,weight:.medium)).lineLimit(1).minimumScaleFactor(0.5).modifier(Etched()).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomLeading)
            }.padding(32)
        }
    }
    /// Upright: the code cut into the plain metal, and the number of the key to compare by eye.
    private var rear:some View {
        CardMetal(pools:[],tilt:.init(x:-hand.light.y,y:hand.light.x)) {
            VStack(spacing:0) {
                QRPlate(text:hub.pass).foregroundStyle(Color(red:0.09,green:0.09,blue:0.10)).aspectRatio(1,contentMode:.fit)
                Spacer(minLength:10)
                VStack(alignment:.leading,spacing:12) { Text(groups).font(.face(size:19,weight:.medium)).monospacedDigit().lineSpacing(5); Text(verbatim:MeshSuite.signature).font(.face(size:14)).opacity(0.8) }.modifier(Etched()).frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.horizontal,30).padding(.vertical,34)
        }
    }
    private var groups:String { let id = Array(hub.me.uppercased()); return stride(from:0,to:id.count,by:4).map { String(id[$0..<min(id.count,$0 + 4)]) }.enumerated().map { $0.offset % 4 == 3 ? $0.element + "\n" : $0.element + " " }.joined().trimmingCharacters(in:.whitespacesAndNewlines) }
}
/// Burned into the metal: grey lines whose lower edge catches the light.
private struct Etched:ViewModifier { func body(content:Content) -> some View { content.foregroundStyle(Color(red:0.36,green:0.355,blue:0.35)).shadow(color:.white.opacity(0.75),radius:0,y:1) } }
/// A card that lies, and stands once it is turned over. Both sides are drawn at the size of the upright one, so nothing blurs.
private struct CardTurn<Front:View,Back:View>:View,@MainActor Animatable {
    var part:Double
    let room:CGFloat, lean:CGSize, light:CGPoint
    @ViewBuilder let front:Front
    @ViewBuilder let back:Back
    init(part:Double,room:CGFloat,lean:CGSize,light:CGPoint,@ViewBuilder front:()->Front,@ViewBuilder back:()->Back) { self.part = part; self.room = room; self.lean = lean; self.light = light; self.front = front(); self.back = back() }
    var animatableData:Double { get { part } set { part = newValue } }
    var body:some View {
        let short = min(room,344), long = short * 1.586, low = room / long, size = low + (1 - low) * part, lift = sin(min(1,max(0,part)) * .pi)
        ZStack {
            if part < 0.5 { front.frame(width:long,height:short) }
            else { back.frame(width:short,height:long).rotationEffect(.degrees(-90)).frame(width:long,height:short).rotation3DEffect(.degrees(180),axis:(x:0,y:1,z:0)) }
        }
        .rotation3DEffect(.degrees(180 * part),axis:(x:0,y:1,z:0),perspective:0.35).rotationEffect(.degrees(90 * part)).scaleEffect(size * (1 + 0.05 * lift))
        .frame(width:room,height:short * low + (long - short * low) * part)
        .rotation3DEffect(.degrees(lean.width),axis:(x:0,y:1,z:0),perspective:0.5).rotation3DEffect(.degrees(lean.height),axis:(x:1,y:0,z:0),perspective:0.5)
        .shadow(color:.black.opacity(0.55),radius:22 + 20 * lift,x:-lean.width * 0.9,y:16 + 22 * lift + lean.height * 0.9)
    }
}
/// What colours lie in the metal.
enum CardColours {
    private static let tints:[(Float,Float,Float)] = [(1.00,0.55,0.36),(1.00,0.80,0.36),(1.00,0.52,0.66),(0.74,0.60,0.98),(0.46,0.72,1.00),(0.42,0.86,0.80),(0.64,0.86,0.46),(1.00,0.42,0.40)]
    /// The colour someone brings to a card.
    static func tint(_ id:String) -> UIColor { let t = tints[Int([UInt8](MeshCode.hash(Data(id.utf8)))[0]) % tints.count]; return UIColor(red:CGFloat(t.0),green:CGFloat(t.1),blue:CGFloat(t.2),alpha:1) }
    /// One small colour of one's own, and one for each person who was checked. Where it lies and which it is comes from the key.
    static func pools(_ own:Data,_ met:[String]) -> [Float] {
        func one(_ seed:Data,_ wide:Float) -> [Float] { let b = [UInt8](MeshCode.hash(seed)).map(Float.init), t = tints[Int(b[0]) % tints.count]; return [0.04 + 0.92 * b[1] / 255,0.02 + 0.59 * b[2] / 255,wide * (0.8 + 0.4 * b[3] / 255),t.0,t.1,t.2] }
        return one(own,met.isEmpty ? 0.21 : 0.16) + met.prefix(24).flatMap { one(Data($0.utf8),max(0.14,0.30 - 0.008 * Float(met.count))) }
    }
}
/// A plate of blasted titanium with a bevelled edge.
private struct CardMetal<Content:View>:View {
    let pools:[Float], tilt:CGPoint
    @ViewBuilder let content:Content
    var body:some View {
        GeometryReader { box in
            let shape = RoundedRectangle(cornerRadius:26,style:.continuous)
            ZStack {
                Rectangle().fill(.white).colorEffect(ShaderLibrary.cardMetal(.float2(box.size),.float2(tilt),.floatArray(pools.isEmpty ? [9,9,0.01,1,1,1] : pools)))
                content
            }.clipShape(shape)
                .overlay { shape.strokeBorder(LinearGradient(colors:[.white,.white.opacity(0.25),Color(white:0.55).opacity(0.7),.white.opacity(0.85)],startPoint:.init(x:0.1 + tilt.x,y:0),endPoint:.init(x:0.9 + tilt.x,y:1)),lineWidth:1.6) }
        }
    }
}
/// Where the card is held. A finger leads; without one it follows the hand that holds the phone.
@MainActor @Observable private final class CardHand {
    private(set) var lean = CGSize.zero
    var light:CGPoint { CGPoint(x:lean.width / 40 + 0.08,y:lean.height / 40) }
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var base:(Double,Double)?
    @ObservationIgnored private var pulled = false
    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1 / 60
        motion.startDeviceMotionUpdates(to:.main) { [weak self] data,_ in MainActor.assumeIsolated { if let g = data?.gravity { self?.follow(g.x,g.y) } } }
    }
    /// The way it is usually held slowly becomes straight.
    private func follow(_ gx:Double,_ gy:Double) {
        guard !pulled else { return }
        let old = base ?? (gx,gy); base = (old.0 + (gx - old.0) * 0.012,old.1 + (gy - old.1) * 0.012)
        let x = max(-14,min(14,(gx - old.0) * 34)), y = max(-14,min(14,(gy - old.1) * 34))
        if abs(x - lean.width) + abs(y - lean.height) > 0.03 { lean = CGSize(width:lean.width + (x - lean.width) * 0.18,height:lean.height + (y - lean.height) * 0.18) }
    }
    func stop() { motion.stopDeviceMotionUpdates(); base = nil }
    func pull(_ by:CGSize) { pulled = true; lean = CGSize(width:max(-24,min(24,by.width / 7)),height:max(-24,min(24,-by.height / 7))) }
    func rest() { pulled = false; lean = .zero; base = nil }
}
/// The engine-turned lines of a banknote, with their numbers taken from a key.
struct Guilloche:Shape {
    let seed:Data
    func path(in r:CGRect) -> Path {
        let b = [UInt8](MeshCode.hash(Data("card pattern".utf8),seed)).map(Double.init), mid = CGPoint(x:r.midX,y:r.midY), size = min(r.width,r.height) / 2
        return Path { path in
            for ring in 0..<3 {
                let k = ring * 6, petals = 5 + Double(Int(b[k]) % 9), knots = 11 + Double(Int(b[k + 1]) % 23), deep = 0.07 + b[k + 2] / 255 * 0.13, fine = 0.02 + b[k + 3] / 255 * 0.05, start = b[k + 4] / 255 * .pi * 2
                let mean = 0.86 - Double(ring) * 0.27, lines = 9 - ring
                for line in 0..<lines {
                    let shift = Double(line) / Double(lines) * .pi * 2, steps = 540
                    for n in 0...steps {
                        let t = Double(n) / Double(steps) * .pi * 2, d = size * (mean - deep + deep * cos(petals * t + shift + start) + fine * sin(knots * t - shift))
                        let p = CGPoint(x:mid.x + cos(t) * d,y:mid.y + sin(t) * d); if n == 0 { path.move(to:p) } else { path.addLine(to:p) }
                    }
                }
            }
        }
    }
}
/// The code, with round dots. Drawn once for each text.
struct QRPlate:View {
    let text:String
    private static let context = CIContext()
    private static var last:(String,(Int,[Bool]))?
    /// Ready before the card has turned.
    private var grid:(Int,[Bool]) { if let last = Self.last, last.0 == text { return last.1 }; let made = Self.read(text); Self.last = (text,made); return made }
    var body:some View {
        Canvas { pen,size in
            let (n,dots) = grid; guard n > 0 else { return }
            let one = size.width / CGFloat(n); var path = Path()
            func eye(_ x:Int,_ y:Int) -> Bool { (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7) }
            for y in 0..<n { for x in 0..<n where dots[y * n + x] && !eye(x,y) {
                // Neighbours in a row grow together, which cameras read more easily than single dots.
                var end = x; while end + 1 < n, dots[y * n + end + 1], !eye(end + 1,y) { end += 1 }
                if x > 0, dots[y * n + x - 1], !eye(x - 1,y) { continue }
                path.addRoundedRect(in:.init(x:CGFloat(x) * one,y:CGFloat(y) * one + one * 0.04,width:CGFloat(end - x + 1) * one,height:one * 0.92),cornerSize:.init(width:one * 0.46,height:one * 0.46))
            } }
            pen.fill(path,with:.foreground)
            for (x,y) in [(0,0),(n - 7,0),(0,n - 7)] { let box = CGRect(x:CGFloat(x) * one,y:CGFloat(y) * one,width:one * 7,height:one * 7)
                pen.stroke(Path(roundedRect:box.insetBy(dx:one / 2,dy:one / 2),cornerRadius:one * 1.9,style:.continuous),with:.foreground,lineWidth:one); pen.fill(Path(roundedRect:box.insetBy(dx:one * 2,dy:one * 2),cornerRadius:one,style:.continuous),with:.foreground) }
        }
    }
    private static func read(_ text:String) -> (Int,[Bool]) {
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(text.utf8); filter.correctionLevel = "L"
        guard let image = filter.outputImage else { return (0,[]) }
        let n = Int(image.extent.width); var bytes = [UInt8](repeating:0,count:n * n * 4)
        context.render(image,toBitmap:&bytes,rowBytes:n * 4,bounds:image.extent,format:.RGBA8,colorSpace:CGColorSpaceCreateDeviceRGB())
        let all = (0..<n * n).map { bytes[$0 * 4] < 128 }
        // The quiet edge belongs to the plate, not to the code.
        let rows = (0..<n).filter { y in (0..<n).contains { all[y * n + $0] } }; guard let a = rows.first, let z = rows.last else { return (0,[]) }
        let m = z - a + 1; return (m,(0..<m * m).map { all[($0 / m + a) * n + $0 % m + a] })
    }
}
