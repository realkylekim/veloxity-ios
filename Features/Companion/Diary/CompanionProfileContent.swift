import SwiftUI

/// Display-only profile copy. Every section is optional, so a character with
/// less to say simply gets a shorter page. None of it is conversation context.
struct CompanionProfileContent {
    struct Question: Identifiable { let id: String; let question: String; let answer: String }
    let tags: [String]
    let intro: [String]
    let questions: [Question]
    let funFact: String?
    let likes: [String]
    let dislikes: [String]
    let quote: String?
}

extension CompanionCharacter {
    @MainActor var profile: CompanionProfileContent {
        func copy(_ key: String) -> String { companionText("companion.profile.\(identity.id).\(key)") }
        func question(_ key: String) -> CompanionProfileContent.Question {
            .init(id: key, question: companionText("companion.profile.ask." + key), answer: copy(key))
        }
        return .init(tags: (1...4).map { copy("tag\($0)") }, intro: [copy("intro1"), copy("intro2")],
                     questions: ["day", "care", "flaw"].map(question), funFact: copy("fact"),
                     likes: [copy("like1"), copy("like2")], dislikes: [copy("dislike1"), copy("dislike2")],
                     quote: copy("quote"))
    }

}

/// Bundled art for one appearance, decoded away from the main thread.
struct CompanionStill: View {
    enum Kind: String { case hero = "Intro-Metal.jpg", cutout = "Portrait-Cutout.heic" }
    let look: CompanionCharacter
    let kind: Kind
    @State private var image: UIImage?

    static func load(_ look: CompanionCharacter, _ kind: Kind) -> UIImage? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let url = root.appending(path: "CompanionAssets/Characters/\(look.id)/\(kind.rawValue)")
        return UIImage(contentsOfFile: url.path)?.preparingForDisplay()
    }

    var body: some View {
        Color.clear
            .overlay(alignment: .top) {
                if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: look) {
                let next = await Task.detached(priority: .userInitiated) { [look, kind] in Self.load(look, kind) }.value
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { image = next }
            }
    }
}

enum CompanionPage {
    static let margin: CGFloat = 28
    static let card = Color(red: 0.085, green: 0.083, blue: 0.10)
    static let lime = Color(red: 0.80, green: 0.98, blue: 0.22)
    static let pink = Color(red: 1, green: 0.30, blue: 0.72)
    static let flame = Color(red: 1, green: 0.23, blue: 0.18)

    /// The companion's own wide type. The app's faces have no expanded width.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .heavy, relativeTo style: Font.TextStyle = .largeTitle) -> Font {
        .system(size: UIFontMetrics(forTextStyle: style == .title ? .title1 : .largeTitle).scaledValue(for: size),
                weight: weight).width(.expanded)
    }

    @MainActor static func diaryLabel(_ character: CompanionCharacter) -> String {
        String(format: companionText("companion.diary.of"), character.name)
    }
}


/// Wraps tags onto as many lines as the language needs.
struct CompanionTagFlow: Layout {
    var spacing: CGFloat = 7

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames = [CGRect](), x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            frames.append(CGRect(origin: .init(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, rows(bounds.width, subviews).frames) {
            view.place(at: .init(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size))
        }
    }
}

struct CompanionPageDots: View {
    let count: Int
    let index: Int
    var body: some View {
        // A long diary keeps a short window of dots around the open page.
        let shown = min(count, 7)
        let start = min(max(0, index - shown / 2), count - shown)
        HStack(spacing: 6) {
            ForEach(start..<start + shown, id: \.self) { page in
                Capsule().fill(.white.opacity(page == index ? 1 : 0.32))
                    .frame(width: page == index ? 22 : 6, height: 6)
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(String(format: companionText("companion.diary.page"), index + 1, count))
        .opacity(count > 1 ? 1 : 0)
        .accessibilityHidden(count < 2)
    }
}
