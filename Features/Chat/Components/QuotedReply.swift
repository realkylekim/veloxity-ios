import UIKit

struct QuotedReply:Codable,Equatable {
    let id:UUID
    let name:String
    let text:String
    let local:Bool
}

final class ReplyStrip:UIControl {
    init(_ reply:QuotedReply,inside:Bool,jump:@escaping ()->Void,clear:(()->Void)? = nil) {
        super.init(frame:.zero)
        let ink:UIColor = inside ? TideTheme.bubbleInk : .label
        let tint:UIColor = inside ? ink : TideTheme.controlAccent.color
        let inComposer = clear != nil && !inside
        let rail = UIView()
        rail.backgroundColor = tint
        rail.layer.cornerRadius = inComposer ? 1.5 : 0
        rail.isUserInteractionEnabled = false
        install(rail)
        let name = UILabel(), text = UILabel()
        name.text = reply.name
        name.font = .face(ofSize:UIFont.face(forTextStyle:.subheadline).pointSize,weight:.semibold)
        name.textColor = tint
        name.numberOfLines = 1
        text.text = reply.text.replacingOccurrences(of:"\n",with:" ")
        text.font = .face(forTextStyle:.subheadline)
        text.textColor = ink.withAlphaComponent(0.84)
        text.numberOfLines = 1
        text.lineBreakMode = .byTruncatingTail
        for child in [name,text] {
            TaiwanFlag.apply(to: child)
            child.adjustsFontForContentSizeCategory = true
            child.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        if inside {
            let minimum = widthAnchor.constraint(greaterThanOrEqualToConstant:min(244,ceil(text.intrinsicContentSize.width)+24))
            minimum.priority = .defaultHigh
            minimum.isActive = true
        }
        let copy = UIStackView(arrangedSubviews:[name,text])
        copy.axis = .vertical
        copy.spacing = 2
        copy.isUserInteractionEnabled = false
        install(copy)
        // In the composer the bar starts where the text under it starts. In a bubble it is the edge of the quote.
        let point:CGFloat = 0
        let close = UIButton(type:.system)
        if let clear {
            close.setImage(glyph("xmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.semibold)),for:.normal)
            close.tintColor = TideTheme.reply.color
            close.accessibilityLabel = L10n.string("accessibility.quoted_reply.cancel_reply", table: .accessibility)
            close.accessibilityIdentifier = "reply.cancel"
            close.addAction(UIAction { _ in clear() },for:.touchUpInside)
            install(close)
            NSLayoutConstraint.activate([close.trailingAnchor.constraint(equalTo:trailingAnchor),
                close.centerYAnchor.constraint(equalTo:centerYAnchor),close.widthAnchor.constraint(equalToConstant:44),close.heightAnchor.constraint(equalToConstant:44)])
        } else {
            backgroundColor = ink.withAlphaComponent(0.11)
            // The bubble's corner less the gap around the quote.
            layer.cornerRadius = inside ? 11 : 12
            layer.cornerCurve = .continuous
            clipsToBounds = true
        }
        let jumpButton = UIButton(type:.custom)
        jumpButton.accessibilityIdentifier = inside ? "reply.source" : "reply.preview"
        jumpButton.accessibilityLabel = reply.name + ", " + reply.text
        jumpButton.addAction(UIAction { _ in jump() },for:.touchUpInside)
        install(jumpButton)
        let verticalPad:CGFloat = inComposer ? 4 : 6
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo:leadingAnchor,constant:point),
            rail.widthAnchor.constraint(equalToConstant:3),
            rail.topAnchor.constraint(equalTo:inComposer ? copy.topAnchor : topAnchor,constant:inComposer ? 1 : 0),
            rail.bottomAnchor.constraint(equalTo:inComposer ? copy.bottomAnchor : bottomAnchor,constant:inComposer ? -1 : 0),
            copy.leadingAnchor.constraint(equalTo:rail.trailingAnchor,constant:9),
            copy.trailingAnchor.constraint(equalTo:clear == nil ? trailingAnchor : close.leadingAnchor,constant:clear == nil ? -11 : -4),
            copy.topAnchor.constraint(equalTo:topAnchor,constant:verticalPad),
            copy.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-verticalPad),
            jumpButton.leadingAnchor.constraint(equalTo:leadingAnchor),jumpButton.trailingAnchor.constraint(equalTo:copy.trailingAnchor),
            jumpButton.topAnchor.constraint(equalTo:topAnchor),jumpButton.bottomAnchor.constraint(equalTo:bottomAnchor)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}

extension NativeWorkspace {
    func jumpToReply(_ id:UUID) {
        guard let index = thread?.turns.firstIndex(where:{ $0.id == id }) else {
            if !botMode, !temporary, let source = archive?.threads.first(where:{ thread in
                thread.deleted == nil && thread.locked != true && thread.bot != true && thread.turns.contains(where:{ $0.id == id })
            }) {
                saveCurrentDraft()
                open(.thread(source.id.uuidString))
                let loading = requestTask
                Task { [weak self] in
                    await loading?.value
                    guard let self,thread?.id == source.id,thread?.turns.contains(where:{ $0.id == id }) == true else { return }
                    jumpToReply(id)
                }
                return
            }
            status.text = L10n.string("chat.quoted_reply.original_message_unavailable", table: .chat)
            return
        }
        TouchFeedback.shared.play(.detent)
        revealMessage(index)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [weak self] in
            guard let self,thread?.turns.firstIndex(where:{ $0.id == id }) == index,
                  let cell = table.cellForRow(at:IndexPath(row:index,section:0)) else { return }
            cell.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.14)
            UIView.animate(withDuration:0.65,delay:0.13,options:[.allowUserInteraction]) { cell.backgroundColor = .clear }
        }
    }
}
