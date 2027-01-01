#if !COMPANION_STANDALONE
import SwiftUI

/// Her name, with the way into her film beside it.
struct CompanionNamePlate<Name: View>: View {
    var film: CompanionFilm?
    @ViewBuilder let name: Name

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            name.allowsHitTesting(false)
            if let film { CompanionFilmButton(film: film) }
        }
    }
}

/// Steps aside while the film is on, so nothing is written across her face.
struct CompanionFilmCurtain<Content: View>: View {
    var film: CompanionFilm?
    @ViewBuilder let content: Content

    var body: some View {
        if let film { Watching(film: film, content: content) } else { content }
    }

    private struct Watching: View {
        @ObservedObject var film: CompanionFilm
        let content: Content
        var body: some View {
            content.opacity(film.isPlaying ? 0 : 1).animation(.easeInOut(duration: 0.35), value: film.isPlaying)
        }
    }
}

/// Plays the film. It leaves while the film is on and returns with her. Until
/// then a touch on the picture ends it early.
private struct CompanionFilmButton: View {
    @ObservedObject var film: CompanionFilm
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if film.isAvailable, !film.isPlaying { button }
        }
        .frame(width: 48, height: 48)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.38, bounce: 0.16), value: film.isPlaying)
    }

    private var button: some View {
        Button {
            TouchFeedback.shared.play(.detent)
            film.play()
        } label: {
            Image(icon: "play.fill")
                .font(.face(size: 18, weight: .semibold))
                // A triangle's weight sits left of its box.
                .offset(x: 1.5)
                .frame(width: 48, height: 48).contentShape(.circle)
        }
        .buttonStyle(CompanionPressStyle())
        .glassEffect(.regular.tint(.black.opacity(0.18)).interactive(!reduceMotion), in: .circle)
        .hoverEffect(.lift)
        .accessibilityLabel(companionText("companion.film.play"))
        .accessibilityIdentifier("companion.film")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
    }
}

/// The picture above the page. VoiceOver hears what a touch will do.
struct CompanionFilmTouch: ViewModifier {
    let film: CompanionFilm?
    let name: String

    func body(content: Content) -> some View {
        if let film { Watching(film: film, name: name, content: content) } else { content.accessibilityLabel(name) }
    }

    private struct Watching: View {
        @ObservedObject var film: CompanionFilm
        let name: String
        let content: Content
        var body: some View { content.accessibilityLabel(film.isPlaying ? companionText("companion.film.stop") : name) }
    }
}

/// The page without a stage behind it: the same night and the same light.
struct CompanionNight: View {
    var body: some View {
        GeometryReader { proxy in
            let halo = Color(red: 0.46, green: 0.60, blue: 0.92)
            ZStack {
                LinearGradient(colors: [Color(red: 0.047, green: 0.059, blue: 0.094), Color(red: 0.024, green: 0.027, blue: 0.043)],
                               startPoint: .top, endPoint: .init(x: 0.5, y: 0.6))
                RadialGradient(colors: [halo.opacity(0.17), halo.opacity(0.06), .clear], center: .init(x: 0.5, y: 0.26),
                               startRadius: 0, endRadius: proxy.size.height * 0.34)
            }
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
}
#endif
