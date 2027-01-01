import UIKit

/// An empty chat opens on one mark and one line. The composer asks the rest.
final class HomeGreeting:UIStackView {
    init(_ greeting:String) {
        super.init(frame:.zero)
        axis = .vertical
        alignment = .center
        spacing = 18
        let mark = NeedleMark(side:40)
        let line = label(greeting,.title,color:TideTheme.greeting)
        line.font = TideTheme.serif(30,.regular,.title1)
        line.textAlignment = .center
        line.accessibilityTraits.insert(.header)
        addArrangedSubview(mark)
        addArrangedSubview(line)
    }
    required init(coder:NSCoder) { fatalError() }
}
