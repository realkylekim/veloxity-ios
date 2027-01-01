import SwiftUI
import UIKit

/// An empty place in a SwiftUI page: a drawing, a serif line and one sentence.
struct InkState:View {
    let kind:InkSketch.Kind
    let title:String
    var detail = ""
    var body:some View {
        VStack(spacing:16) {
            InkDrawing(kind:kind,side:104).accessibilityHidden(true)
            VStack(spacing:8) {
                Text(title).font(Font(TideTheme.serif(24,.regular,.title2))).multilineTextAlignment(.center)
                    .foregroundStyle(Color(uiColor:TideTheme.ink.color)).accessibilityAddTraits(.isHeader)
                if !detail.isEmpty {
                    Text(detail).font(.face(.subheadline)).multilineTextAlignment(.center)
                        .foregroundStyle(Color(uiColor:TideTheme.reply.color)).frame(maxWidth:320)
                }
            }
        }
        .frame(maxWidth:.infinity).padding(.vertical,24)
    }
}

/// The same thing for a UIKit page that already has a stack or a cell to put it in.
final class InkNote:UIStackView {
    init(_ kind:InkSketch.Kind,_ title:String,_ detail:String = "") {
        super.init(frame:.zero)
        axis = .vertical; alignment = .center; spacing = 8
        let drawing = InkSketch(kind,side:104)
        addArrangedSubview(drawing)
        setCustomSpacing(16,after:drawing)
        let headline = UILabel()
        headline.text = title
        headline.font = TideTheme.serif(24,.regular,.title2)
        headline.adjustsFontForContentSizeCategory = true
        headline.textColor = TideTheme.ink.color
        headline.textAlignment = .center; headline.numberOfLines = 0
        headline.accessibilityTraits.insert(.header)
        addArrangedSubview(headline)
        guard !detail.isEmpty else { return }
        let words = UILabel()
        words.text = detail
        words.font = .face(forTextStyle:.subheadline)
        words.adjustsFontForContentSizeCategory = true
        words.textColor = TideTheme.reply.color
        words.textAlignment = .center; words.numberOfLines = 0
        addArrangedSubview(words)
    }
    required init(coder:NSCoder) { fatalError() }
}
