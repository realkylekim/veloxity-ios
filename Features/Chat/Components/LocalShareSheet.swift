import SwiftUI

private struct LocalShareCardDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        if context.dynamicTypeSize.isAccessibilitySize {
            return context.maxDetentValue
        }
        let width = min(440, max(300, UIScreen.main.bounds.width))
        let fitted = 264 + (width - 32) * 272 / 372
        return min(context.maxDetentValue, fitted)
    }
}

private struct ReplyShareControllerRepresentable: UIViewControllerRepresentable {
    let make: () -> ReplyShareController

    func makeUIViewController(context: Context) -> ReplyShareController {
        make()
    }

    func updateUIViewController(_ controller: ReplyShareController, context: Context) {}
}

// Keep private exports on device. Only conversation shares can request a public URL.
struct LocalFileShareSheet: View {
    let url: URL
    var body: some View {
        ReplyShareControllerRepresentable { ReplyShareController(files: [url]) }
            .ignoresSafeArea()
            .presentationDetents([.custom(LocalShareCardDetent.self), .large])
            .presentationDragIndicator(.visible)
    }
}

struct LocalTextShareSheet: View {
    let text: String
    var body: some View {
        ReplyShareControllerRepresentable { ReplyShareController(localText: text) }
            .ignoresSafeArea()
            .presentationDetents([.custom(LocalShareCardDetent.self), .large])
            .presentationDragIndicator(.visible)
    }
}
