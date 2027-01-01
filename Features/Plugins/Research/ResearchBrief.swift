import UIKit

/// The editor, import action and run action share a focus perimeter. The source
/// mode always reflects what the server will actually fetch.
final class ResearchBrief:UIStackView,UITextViewDelegate {
    let input:UITextView
    let submit:UIButton
    let attachment:UIButton
    let optics=UIView()
    let box=UIStackView()
    let headline=UILabel()
    let placeholder=UILabel()
    let source=UILabel()
    let bar=UIStackView()
    private let subtitle=UILabel()
    private var height:NSLayoutConstraint!
    var importName:String?
    private var adjusting=false
    var requiresLogin=false {didSet {update()}}

    init(input:UITextView,submit:UIButton,attachment:UIButton) {
        self.input=input
        self.submit=submit
        self.attachment=attachment
        super.init(frame:.zero)
        axis = .vertical
        spacing=10
        for label in [headline,subtitle,placeholder,source] {
            label.adjustsFontForContentSizeCategory=true
            label.numberOfLines=0
        }
        headline.font=TideTheme.serif(28,.regular,.title1)
        headline.textAlignment = .center
        headline.accessibilityTraits = .header
        subtitle.text=L10n.string("common.research_brief.compare_sources_and_build_a", table: .common)
        subtitle.textAlignment = .center
        subtitle.font = .face(forTextStyle:.subheadline)
        subtitle.textColor = .researchDetail
        let prelude = PluginPrelude("research",title:headline,detail:subtitle)
        optics.install(prelude)
        prelude.pinEdges(to:optics)
        addArrangedSubview(optics)
        setCustomSpacing(18,after:optics)
        box.axis = .vertical
        box.spacing=4
        box.backgroundColor = TideTheme.column.color
        box.layer.cornerRadius=26
        box.layer.cornerCurve = .continuous
        box.isLayoutMarginsRelativeArrangement=true
        box.directionalLayoutMargins = .init(top:2,leading:10,bottom:10,trailing:10)
        addArrangedSubview(box)
        addArrangedSubview(PluginExamples("research",field:input))
        input.backgroundColor = .clear
        input.delegate=self
        input.textContainerInset = .init(top:16,left:5,bottom:6,right:5)
        height=input.heightAnchor.constraint(equalToConstant:96)
        height.isActive=true
        box.addArrangedSubview(input)
        placeholder.textColor = .researchDetail
        placeholder.isAccessibilityElement=false
        placeholder.font = .face(forTextStyle:.body)
        input.install(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo:input.frameLayoutGuide.leadingAnchor,constant:10),
            placeholder.trailingAnchor.constraint(equalTo:input.frameLayoutGuide.trailingAnchor,constant:-10),
            placeholder.topAnchor.constraint(equalTo:input.frameLayoutGuide.topAnchor,constant:16)
        ])
        bar.alignment = .center
        bar.spacing=9
        box.addArrangedSubview(bar)
        bar.addArrangedSubview(attachment)
        source.font = .face(forTextStyle:.footnote)
        source.textColor = .researchDetail
        bar.addArrangedSubview(source)
        bar.addArrangedSubview(submit)
        attachment.configuration?.image=UIImage(icon:"paperclip")
        attachment.configuration?.contentInsets = .zero
        for button in [attachment,submit] {
            let width=button.widthAnchor.constraint(equalToConstant:44)
            width.priority=UILayoutPriority(999)
            width.isActive=true
            button.heightAnchor.constraint(equalToConstant:44).isActive=true
        }
        submit.configuration?.image=UIImage(icon:"arrow.up",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.semibold))
        submit.configuration?.contentInsets = .zero
        submit.configuration?.imagePadding=0
        submit.configuration?.cornerStyle = .capsule
        registerForTraitChanges([UITraitUserInterfaceStyle.self,UITraitPreferredContentSizeCategory.self]) { (v:ResearchBrief,_:UITraitCollection) in v.update() }
        configure(false)
    }
    required init(coder:NSCoder) {fatalError()}

    func configure(_ refining:Bool) {
        if adjusting != refining {
            adjusting=refining
            optics.isHidden = refining
            attachment.isHidden = refining
            arrangedSubviews.compactMap { $0 as? PluginExamples }.forEach { $0.isHidden = refining }
        }
        submit.accessibilityLabel=refining ? L10n.string("accessibility.research_brief.refine_research", table: .accessibility) : L10n.string("accessibility.research_brief.start_research", table: .accessibility)
        input.accessibilityLabel=refining ? L10n.string("accessibility.research_brief.adjust_the_brief", table: .accessibility) : L10n.string("accessibility.research_brief.research_question", table: .accessibility)
        headline.text=L10n.string("common.research_brief.what_should_we_explore", table: .common)
        placeholder.text=refining ? L10n.string("common.research_brief.add_a_follow_up_or", table: .common) : L10n.string("common.research_brief.ask_a_question_or_paste", table: .common)
        update()
    }
    func update(){
        box.layer.borderColor=(input.isFirstResponder ? tintColor : UIColor.separator).withAlphaComponent(input.isFirstResponder ? 0.85 : 0.27).cgColor
        box.layer.borderWidth=input.isFirstResponder ? 1.4:0.7
        let value=input.text.trimmingCharacters(in:.whitespacesAndNewlines)
        placeholder.isHidden = !input.text.isEmpty
        source.text=adjusting ? L10n.string("common.research_brief.update_brief", table: .common) : importName ?? (value.localizedCaseInsensitiveContains("https://") ? L10n.string("common.research_brief.linked_pages_only", table: .common) : L10n.string("common.research_brief.search_the_web", table: .common))
        if !adjusting && importName == nil && !value.localizedCaseInsensitiveContains("https://") {
            source.text = L10n.string("plugin.research.sources",table:.common)
        }
        source.numberOfLines=2
        submit.configuration?.title=nil
        submit.isEnabled = !requiresLogin && !value.isEmpty && submit.configuration?.showsActivityIndicator != true
        let size=UIFont.face(forTextStyle:.body).lineHeight
        height.constant=max(adjusting ? 72:98,min(240,4*size+16))
    }
    func textViewDidBeginEditing(_ textView:UITextView){
        update()
        if let scroll=superview?.superview as? UIScrollView {
            scroll.scrollRectToVisible(box.convert(box.bounds,to:scroll).insetBy(dx:0,dy:-12),animated:!UIAccessibility.isReduceMotionEnabled)
        }
    }
    func textViewDidEndEditing(_ textView:UITextView){update()}
    func textViewDidChange(_ textView:UITextView){update()}
}

/// Preserve the original abstract. UILabel chooses a line break for the
/// actual width and type size, instead of cutting the excerpt mid-word.
struct SourcePreview {
    let metadata:String
    let body:String

    init(title:String,snippet:String) {
        let navigation="(?i)^(?:.*?from wikipedia, the free encyclopedia|jump to (?:content|navigation))\\s*"
        var excerpt=snippet.trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:navigation,with:"",options:.regularExpression)
        var citation=""
        if !title.isEmpty,let range=excerpt.range(of:title,options:.caseInsensitive) {
            let prefix=excerpt[..<range.lowerBound].trimmingCharacters(in:.whitespacesAndNewlines)
            let rest=excerpt[range.upperBound...].trimmingCharacters(in:.whitespacesAndNewlines)
            if prefix.hasSuffix("·") || (prefix.isEmpty && (rest.isEmpty || rest.hasPrefix("Abstract "))) {
                citation=prefix.dropLast().trimmingCharacters(in:.whitespacesAndNewlines)
                excerpt=rest
            }
        }
        metadata=citation
        body=excerpt.replacingOccurrences(of:"(?i)^abstract(?:\\s*[:.—])?\\s+",with:"",options:.regularExpression)
    }
}

extension UIColor {
    static let researchDetail=UIColor { traits in
        if traits.accessibilityContrast == .high {return UIColor.label.resolvedColor(with:traits)}
        return UIColor(white:traits.userInterfaceStyle == .dark ? 0.75:0.36,alpha:1)
    }
}

/// The row already announces its complete status and time. Drawing this
/// decorative symbol avoids exposing a second, localized SF Symbol name.
final class ActivityGlyph:UIView {
    private let symbol:UIImage?
    init(_ name:String) {
        symbol=UIImage(icon:name,withConfiguration:UIImage.SymbolConfiguration(pointSize:16))
        super.init(frame:.zero)
        isOpaque=false
        isAccessibilityElement=false
        isUserInteractionEnabled=false
        widthAnchor.constraint(equalToConstant:20).isActive=true
        heightAnchor.constraint(equalToConstant:20).isActive=true
    }
    required init?(coder:NSCoder) {fatalError()}
    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsDisplay()
    }
    override func draw(_ rect:CGRect) {
        guard let symbol else {return}
        let fit=min(1,bounds.width/symbol.size.width,bounds.height/symbol.size.height)
        let size=CGSize(width:symbol.size.width*fit,height:symbol.size.height*fit)
        let origin=CGPoint(x:bounds.midX-size.width/2,y:bounds.midY-size.height/2)
        symbol.withTintColor(tintColor,renderingMode:.alwaysOriginal).draw(in:CGRect(origin:origin,size:size))
    }
}
