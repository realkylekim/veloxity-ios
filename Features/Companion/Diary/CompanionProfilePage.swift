import SwiftUI

struct CompanionProfilePage: View {
    let look: CompanionCharacter
    var live = false
    var film: CompanionFilm?
    var height: CGFloat = 900
    var split = false
    var scrolled: (CompanionOverview.Route, CGFloat) -> Void = { _, _ in }
    var tap: () -> Void = {}
    private var profile: CompanionProfileContent { look.profile }
    private static let tagColors: [(Color, Color)] = [
        (Color(red: 1, green: 0.55, blue: 0), .black), (CompanionPage.pink, .black),
        (Color(red: 0.31, green: 0.22, blue: 0.98), .white), (Color(red: 1, green: 0.85, blue: 0.1), .black)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if split {
                    title.padding(.top, min(100, height * 0.06))
                } else {
                    CompanionHero(height: min(760, height * 0.76)) {
                        Group {
                            if live { Color.clear } else { CompanionStill(look: look, kind: .hero) }
                        }
                        .contentShape(.rect)
                        .onTapGesture { TouchFeedback.shared.play(.detent); tap() }
                        .accessibilityElement().modifier(CompanionFilmTouch(film: film, name: look.name)).accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("companion.portrait")
                    } title: { title }
                }
                details
                    .padding(.horizontal, CompanionPage.margin).padding(.top, 24)
                    .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
            }
            .padding(.bottom, split ? 96 : 56)
            .background { CompanionTopStop() }
        }
        .modifier(CompanionPageFollow(height: height, split: split) { scrolled(.profile, $0) })
        .accessibilityIdentifier("companion.profile")
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 18) {
            CompanionTagFlow {
                ForEach(Array(profile.tags.enumerated()), id: \.offset) { index, tag in
                    let color = Self.tagColors[index % Self.tagColors.count]
                    Text(verbatim: tag).font(.system(.footnote, weight: .bold).width(.expanded))
                        .foregroundStyle(color.1).padding(.horizontal, 8).padding(.vertical, 5)
                        .background(color.0, in: .rect(cornerRadius: 3))
                }
            }
            .allowsHitTesting(false)
            CompanionNamePlate(film: film) {
                Text(verbatim: look.name).font(CompanionPage.display(62)).tracking(-2)
                    .lineLimit(1).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.horizontal, CompanionPage.margin)
        .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 40) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(profile.intro, id: \.self) { Text(verbatim: $0) }
            }.font(.face(.title3,.medium)).fixedSize(horizontal: false, vertical: true)
            if let first = profile.questions.first { answer(first) }
            if let fact = profile.funFact { callout("companion.profile.funFact", fact, CompanionPage.lime, -1.2) }
            if profile.questions.count > 1 { answer(profile.questions[1]) }
            if !profile.likes.isEmpty || !profile.dislikes.isEmpty { tastes }
            ForEach(profile.questions.dropFirst(2)) { answer($0) }
            if let quote = profile.quote { callout("companion.profile.quote", quote, CompanionPage.pink, -0.9) }
        }
    }

    private func answer(_ item: CompanionProfileContent.Question) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: item.question).font(.body).foregroundStyle(.white.opacity(0.58)).accessibilityAddTraits(.isHeader)
            Text(verbatim: item.answer).font(.face(.title3,.medium)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func callout(_ key: String, _ text: String, _ color: Color, _ angle: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(companionText(key)).font(.face(.body,.medium)).foregroundStyle(color)
            Text(verbatim: text).font(.face(.title,.semibold)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CompanionCard(radius: 12))
        .rotationEffect(.degrees(angle))
        .accessibilityElement(children: .combine)
    }

    private var tastes: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 26) { likes; dislikes }
            VStack(alignment: .leading, spacing: 26) { likes; dislikes }
        }
    }
    private var likes: some View { list("companion.profile.like", profile.likes, "checkmark", CompanionPage.lime) }
    private var dislikes: some View { list("companion.profile.dislike", profile.dislikes, "minus", CompanionPage.pink) }

    private func list(_ key: String, _ items: [String], _ symbol: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(companionText(key)).font(.body).foregroundStyle(.white.opacity(0.58)).accessibilityAddTraits(.isHeader)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(icon: symbol).font(.face(.subheadline,.semibold)).foregroundStyle(color)
                        .frame(width: 18).accessibilityHidden(true)
                    Text(verbatim: item).font(.face(.body,.medium))
                }
            }
        }
    }
}

/// Owns the size, the fade into the page and the title position. The media is
/// any view that fills its frame, so a still or a video lays out identically.
struct CompanionHero<Media: View, Title: View>: View {
    let height: CGFloat
    @ViewBuilder let media: Media
    @ViewBuilder let title: Title

    var body: some View {
        media
            .frame(maxWidth: .infinity).frame(height: height)
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.56), .init(color: .black.opacity(0.5), location: 0.80),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) { title }
    }
}
