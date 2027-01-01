import ImagePlayground
import SwiftUI
import UIKit

/// A picture being made: wet paint that keeps moving. It never shows a
/// percentage, because nothing reports one. When the picture arrives, the paint
/// takes its colors and draws them into place.
final class ImageWorkField: UIView {
    private let model = ImageWork()

    init(resolving: Bool = false) {
        super.init(frame: .zero)
        let field = UIHostingConfiguration { ImageWorkView(model: model).typed() }.margins(.all, 0).makeContentView()
        install(field)
        field.pinEdges(to: self)
        isUserInteractionEnabled = false
        isAccessibilityElement = !resolving
        accessibilityLabel = L10n.string("chat.image.creating", table: .chat)
        accessibilityTraits = .updatesFrequently
        accessibilityIdentifier = "image-work"
        if !resolving { heightAnchor.constraint(equalTo: widthAnchor).isActive = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Turns the paint into the picture, then uncovers the real one beneath it.
    func resolve(into picture: UIImage, revealed: @escaping () -> Void) {
        guard !UIAccessibility.isReduceMotionEnabled, window != nil else {
            revealed()
            UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }, completion: { _ in self.removeFromSuperview() })
            return
        }
        model.picture = picture
        model.opened = Date()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(ImageWork.reveal + 0.05))
            revealed()
            self?.removeFromSuperview()
        }
    }
}

@MainActor @Observable private final class ImageWork {
    static let reveal = 1.7
    var picture: UIImage?
    var opened: Date?
}

private struct ImageWorkView: View {
    let model: ImageWork
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { frame in
            // The scene phase is not reported inside a UIKit cell, so it cannot decide when to pause.
            TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { timeline in
                // One clock for every field, so the arriving picture continues the same strokes.
                let time = reduceMotion ? 6.2 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2000)
                let passed = model.opened.map { min(1, max(0, timeline.date.timeIntervalSince($0) / ImageWork.reveal)) } ?? 0
                let dark = scheme == .dark ? 1.0 : 0, size = frame.size
                let accent = Color(uiColor: TideTheme.accentChoice == .white ? TideTheme.secondary.color : TideTheme.controlAccent.color)
                if let picture = model.picture {
                    Image(uiImage: picture).resizable().scaledToFit().frame(width: size.width, height: size.height)
                        .layerEffect(ShaderLibrary.imageSettle(.float2(size), .float(time), .float(dark), .color(accent), .float(passed)),
                                     maxSampleOffset: CGSize(width: size.width * 0.45, height: size.height * 0.45))
                } else {
                    Rectangle().colorEffect(ShaderLibrary.imageWork(.float2(size), .float(time), .float(dark), .color(accent)))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Someone asking for a picture in plain words, without opening a menu.
enum ImageRequest {
    private static let patterns = [
        // English: a verb of making, then either drawing something or a kind of picture.
        #"^(?:(?:hey|hi|ok|okay|please|pls|can you|could you|would you|will you|i want you to|i'd like you to|now)[\s,]+)*(?:draw|paint|sketch|illustrate)\s+(?:me\s+|us\s+)?(?:a|an|some|the|my|our|two|three|several)\s+(?!conclusions?\b|lines? between|parallels?\b|comparisons?\b|blank\b|distinctions?\b|attention\b|map of (?:my|the) (?:plan|project))\S"#,
        #"^(?:(?:hey|hi|ok|okay|please|pls|can you|could you|would you|will you|i want you to|i'd like you to|now)[\s,]+)*(?:generate|create|make|design|render|draw|give)\s+(?:me\s+|us\s+)?(?:a|an|some|another|one)\s+(?:[\w'-]+\s+){0,5}?(?:image|picture|photo|photograph|illustration|drawing|painting|sketch|portrait|wallpaper|poster|logo|sticker|artwork)s?\b(?!\s*(?:book|album|editor|caption|description|prompt|idea|app|frame|folder))"#,
        // Chinese
        #"^(?:請|请|麻煩|麻烦|可以|可不可以|能不能)?(?:你)?(?:再)?(?:幫我|帮我|給我|给我|替我)?(?:畫|画)(?:我|出)?(?:一|兩|两|個|个|隻|只|張|张|幅)"#,
        #"^(?:請|请|麻煩|麻烦|可以|可不可以|能不能)?(?:你)?(?:再)?(?:幫我|帮我|給我|给我|替我)?(?:生成|產生|产生|製作|制作|做|設計|设计)(?:一)?(?:張|张|幅|個|个).{0,40}(?:圖|图|照片|相片|插畫|插画|海報|海报|桌布|壁紙|壁纸|貼圖|标志|標誌)"#,
        // Japanese and Korean put the verb last.
        #"(?:絵|画像|イラスト|写真|ポスター|壁紙|ロゴ)を?(?:描いて|書いて|生成して|作って|つくって)"#,
        #"(?:を|の絵を)描いて(?:ください|くれ|ほしい|$|。|！|!)"#,
        #"(?:그림|이미지|사진|일러스트|포스터|배경화면)(?:을|를)?\s*(?:하나\s*|한\s*장\s*)?(?:그려|만들어|생성해)"#,
        // French, German, Spanish, Italian, Portuguese, Dutch
        #"^(?:dessine|peins|zeichne|male|dibuja|dibújame|pinta|disegna|dipingi|desenhe|desenha|pinte|teken|schilder)(?:-moi|\s+mir|\s+me|\s+voor me)?\s+\S"#,
        #"^(?:(?:bitte|por favor|per favore|peux-tu|kannst du|puedes|puoi|kun je)\s+)?(?:génère|crée|créer|générer|erstelle|generiere|erzeuge|genera|crea|generar|crear|generare|creare|gere|crie|maak|genereer)(?:-moi|\s+mir|\s+me)?\s+(?:une?|eine?n?|uma?|een)\s+(?:\S+\s+){0,3}?(?:image|photo|illustration|bild|foto|imagen|immagine|imagem|illustratie|afbeelding|ilustración|ilustração)"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func matches(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...600).contains(line.count) else { return false }
        let range = NSRange(line.startIndex..., in: line)
        return patterns.contains { $0.firstMatch(in: line, range: range) != nil }
    }
}

/// Asks the system's own picture maker when the conversation stays on this
/// device. The person sees and confirms everything in Apple's sheet.
@MainActor final class PlaygroundPicture: NSObject, ImagePlaygroundViewController.Delegate {
    static var isAvailable: Bool { IntelligencePolicy.current != .onDeviceOnly && ImagePlaygroundViewController.isAvailable }
    private static var current: PlaygroundPicture?
    private var waiting: CheckedContinuation<DraftFile, any Error>?

    static func make(_ text: String, from host: UIViewController) async throws -> DraftFile {
        guard isAvailable, current == nil, host.presentedViewController == nil else { throw HybridRuntime.needsCloud }
        let maker = PlaygroundPicture()
        current = maker
        defer { current = nil }
        let sheet = ImagePlaygroundViewController()
        sheet.concepts = [.text(text)]
        sheet.delegate = maker
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                maker.waiting = waiting
                host.present(sheet, animated: true)
            }
        } onCancel: {
            Task { @MainActor in
                sheet.dismiss(animated: true)
                maker.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ result: Result<DraftFile, any Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }

    func imagePlaygroundViewController(_ controller: ImagePlaygroundViewController, didCreateImageAt url: URL) {
        let image = (try? Data(contentsOf: url)).flatMap(UIImage.init(data:))
        controller.dismiss(animated: true)
        guard let data = image?.pngData() else { finish(.failure(URLError(.cannotDecodeContentData))); return }
        finish(.success(DraftFile(name: "Veloxity-" + UUID().uuidString.prefix(8) + ".png", mime: "image/png", bytes: data)))
    }

    func imagePlaygroundViewControllerDidCancel(_ controller: ImagePlaygroundViewController) {
        controller.dismiss(animated: true)
        finish(.failure(ChatFault(status: 400, message: L10n.string("errors.inline_plugin.stopped", table: .errors))))
    }
}

extension NativeWorkspace {
    /// Whether a picture can be made where this conversation lives.
    var canCreateImages: Bool {
        guard !temporary, let archive else { return false }
        if CustomProvider.active { return archive.attachments.owner == HybridRuntime.deviceSpace }
        if archive.attachments.owner == HybridRuntime.deviceSpace || HybridRuntime.requiresDevice { return PlaygroundPicture.isAvailable }
        return true
    }
}
