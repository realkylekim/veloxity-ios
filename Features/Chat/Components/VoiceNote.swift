import AVFoundation
import UIKit

/// A spoken message in a conversation. The bars are the loudness of this very recording.
final class VoiceNote:UIControl {
    private let url:URL?, seconds:Double, outgoing:Bool
    private let bars = Bars()
    private let glyph = UIImageView()
    private let clock = UILabel()
    private var link:CADisplayLink?
    /// Says whether this recording plays now, and how far it is.
    private let playing:()->Double?
    private static let shapes = NSCache<NSURL,NSArray>()

    init(_ url:URL?,name:String,seconds:Double,outgoing:Bool,state:@escaping ()->Double?,toggle:@escaping ()->Void) {
        self.url = url; self.seconds = seconds; self.outgoing = outgoing; self.playing = state
        super.init(frame:.zero)
        let ink = outgoing ? TideTheme.bubbleInk : TideTheme.ink.color
        let bed = MessageSurface()
        bed.outgoing = outgoing
        bed.isUserInteractionEnabled = false
        install(bed); bed.pinEdges(to:self)
        glyph.tintColor = ink
        glyph.contentMode = .center
        clock.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.digits(ofSize:14,weight:.medium))
        clock.adjustsFontForContentSizeCategory = true
        clock.textColor = ink.withAlphaComponent(0.8)
        bars.ink = ink
        let row = UIStackView(arrangedSubviews:[glyph,bars,clock])
        row.alignment = .center
        row.spacing = 11
        row.isUserInteractionEnabled = false
        install(row)
        let wide = bars.widthAnchor.constraint(equalToConstant:min(168,76 + seconds * 4))
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo:leadingAnchor,constant:15),row.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-16),
            row.topAnchor.constraint(equalTo:topAnchor,constant:8),row.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-8),
            glyph.widthAnchor.constraint(equalToConstant:24),row.heightAnchor.constraint(greaterThanOrEqualToConstant:32),
            bars.heightAnchor.constraint(equalToConstant:28),wide
        ])
        addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); toggle(); self?.refresh() },for:.touchUpInside)
        isEnabled = url != nil
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = name + ", " + Duration.seconds(seconds).formatted(.units(allowed:[.minutes,.seconds],width:.wide))
        refresh()
        if let url { load(url) }
    }
    required init?(coder:NSCoder) { fatalError() }

    override var isHighlighted:Bool { didSet { alpha = isHighlighted ? 0.75 : 1 } }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { link?.invalidate(); link = nil } else { refresh() } }
    @objc private func refresh() {
        let part = playing()
        glyph.image = UIImage(icon:part == nil ? "play.fill" : "pause.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.semibold))
        bars.part = part
        clock.text = Duration.seconds(part.map { seconds * $0 } ?? seconds).formatted(.time(pattern:.minuteSecond))
        accessibilityValue = part == nil ? nil : clock.text
        if part != nil, link == nil, window != nil { let next = CADisplayLink(target:self,selector:#selector(refresh)); next.preferredFramesPerSecond = 30; next.add(to:.main,forMode:.common); link = next }
        if part == nil { link?.invalidate(); link = nil }
    }
    private func load(_ url:URL) {
        if let known = Self.shapes.object(forKey:url as NSURL) as? [Float] { bars.levels = known; return }
        Task { [weak self] in
            guard let found = await Task.detached(priority:.utility,operation:{ Self.levels(url,38) }).value else { return }
            Self.shapes.setObject(found as NSArray,forKey:url as NSURL)
            self?.bars.levels = found
        }
    }
    nonisolated static func levels(_ url:URL,_ count:Int) -> [Float]? {
        guard let file = try? AVAudioFile(forReading:url), file.length > 0 else { return nil }
        let step = AVAudioFrameCount(max(1,file.length / Int64(count)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:step) else { return nil }
        var out:[Float] = []
        while out.count < count, (try? file.read(into:buffer,frameCount:step)) != nil, buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] {
            var sum = Float(0)
            for at in 0..<Int(buffer.frameLength) { sum += samples[at] * samples[at] }
            out.append((sum / Float(buffer.frameLength)).squareRoot())
        }
        guard let top = out.max(), top > 0 else { return out.map { _ in 0 } }
        return out.map { ($0 / top).squareRoot() }
    }

    private final class Bars:UIView {
        var ink = UIColor.label
        var levels:[Float] = [] { didSet { setNeedsDisplay() } }
        var part:Double? { didSet { if part != oldValue { setNeedsDisplay() } } }
        override init(frame:CGRect) { super.init(frame:frame); backgroundColor = .clear; isOpaque = false; contentMode = .redraw }
        required init?(coder:NSCoder) { fatalError() }
        override func draw(_ rect:CGRect) {
            let pitch:CGFloat = 5, thick:CGFloat = 2.8, count = max(1,Int(bounds.width / pitch))
            for at in 0..<count {
                let level = levels.isEmpty ? 0 : CGFloat(levels[min(levels.count - 1,at * levels.count / count)])
                let tall = max(thick,level * bounds.height), x = CGFloat(at) * pitch
                let done = part.map { Double(at) / Double(count) <= $0 } ?? true
                ink.withAlphaComponent(done ? 0.95 : 0.36).setFill()
                UIBezierPath(roundedRect:CGRect(x:x,y:(bounds.height - tall) / 2,width:thick,height:tall),cornerRadius:thick / 2).fill()
            }
        }
    }
}
