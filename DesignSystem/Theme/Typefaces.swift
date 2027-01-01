import CoreText
import SwiftUI
import UIKit

/// The app's own type. Every font in the app comes from here.
///
/// Newsreader sets display text and headings, Instrument Sans the interface,
/// Source Serif 4 what the assistant writes, and JetBrains Mono code. Chinese
/// falls through to the Noto face of the same kind and weight, in the forms the
/// words are written in.
enum Typeface: Hashable, Sendable {
    case heading, interface, reply, code

    private var name:String {
        switch self {
        case .heading: "Newsreader16pt-Regular"
        case .interface: "InstrumentSans-Regular"
        case .reply: "SourceSerif4Roman-Regular"
        case .code: "JetBrainsMono-Regular"
        }
    }
    private var weights:ClosedRange<CGFloat> {
        switch self {
        case .heading: 400...500
        case .interface: 400...600
        case .reply: 400...700
        case .code: 400...600
        }
    }
    private var serif:Bool { self == .heading || self == .reply }

    /// Which forms the shared characters take. One character is written differently in Taiwan, China, Japan and Korea,
    /// and only the words around it say which one is meant.
    enum Script:Hashable,Sendable { case traditional, simplified, japanese, korean
        /// What the person reads. Used when the words do not decide.
        static let reader:Script = {
            for language in Locale.preferredLanguages {
                if language.hasPrefix("ja") { return .japanese }
                if language.hasPrefix("ko") { return .korean }
                if language.hasPrefix("zh-Hans") { return .simplified }
                if language.hasPrefix("zh") || language.hasPrefix("yue") { return language.contains("Hans") ? .simplified : .traditional }
            }
            return .traditional
        }()
        static func of(_ text:String) -> Script {
            var han = "", kana = 0, hangul = 0
            for mark in text.unicodeScalars.prefix(6000) {
                switch mark.value {
                case 0x4E00...0x9FFF, 0x3400...0x4DBF: if han.unicodeScalars.count < 700 { han.unicodeScalars.append(mark) }
                case 0x3041...0x30FF: kana += 1
                case 0xAC00...0xD7A3: hangul += 1
                default: break
                }
            }
            guard !han.isEmpty else { return hangul > 0 ? .korean : kana > 0 ? .japanese : reader }
            if kana * 6 > han.count { return .japanese }
            if hangul * 3 > han.count { return .korean }
            func changed(_ to:String) -> Int {
                guard let other = han.applyingTransform(StringTransform(to),reverse:false) else { return 0 }
                return zip(han.unicodeScalars,other.unicodeScalars).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
            }
            let old = changed("Hant-Hans"), new = changed("Hans-Hant")
            return old == new ? reader : old > new ? .traditional : .simplified
        }
    }

    private struct Key:Hashable { let face:Typeface, size:CGFloat, weight:CGFloat, digits:Bool, italic:Bool, script:Script }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var made:[Key:UIFont] = [:]

    /// Regular carries no explicit variation, so `bold` and `weight` still work on it.
    func font(_ size:CGFloat,_ weight:UIFont.Weight = .regular,digits:Bool = false) -> UIFont {
        make(size,min(weights.upperBound,max(weights.lowerBound,Self.axis(weight))),digits:digits)
    }
    fileprivate func make(_ size:CGFloat,_ value:CGFloat,digits:Bool = false,italic:Bool = false,script:Script = .reader) -> UIFont {
        let key = Key(face:self,size:size,weight:value,digits:digits,italic:italic,script:script)
        Self.lock.lock()
        defer { Self.lock.unlock() }
        if let ready = Self.made[key] { return ready }
        let slanted = switch self { case .reply: "SourceSerif4Italic-Italic"; case .interface: "InstrumentSans-Italic"; default: name }
        var attributes:[CFString:Any] = [kCTFontNameAttribute:italic ? slanted : name]
        if value != 400 {
            attributes[kCTFontVariationAttribute] = [0x77676874:value] // wght
        }
        attributes[kCTFontCascadeListAttribute] = asian(value,script).map { CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute:$0] as CFDictionary) }
        if digits {
            attributes[kCTFontFeatureSettingsAttribute] = [[
                kCTFontFeatureTypeIdentifierKey:kNumberSpacingType,
                kCTFontFeatureSelectorIdentifierKey:kMonospacedNumbersSelector]]
        }
        let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary),size,nil) as UIFont
        Self.made[key] = font
        return font
    }

    /// The faces that carry the characters the Latin one lacks, in the same weight. The second fills what the first misses.
    private func asian(_ weight:CGFloat,_ script:Script) -> [String] {
        // Newsreader stops at medium, which would look light in Chinese.
        let weight = self == .heading && weight >= 500 ? 600 : weight
        let step = weight >= 650 ? "Bold" : weight >= 550 ? "SemiBold" : weight >= 450 ? "Medium" : "Regular"
        // Noto Sans names its instances after the lightest one.
        let old = serif ? "NotoSerifTC-" + step : "NotoSansTC-Thin_" + step, new = serif ? "NotoSerifSC-" + step : "NotoSansSC-Thin_" + step
        return switch script {
        case .traditional: [old,new]
        case .simplified: [new,old]
        case .japanese: [serif ? (weight >= 550 ? "HiraMinProN-W6" : "HiraMinProN-W3") : (weight >= 550 ? "HiraginoSans-W6" : "HiraginoSans-W3"),old,new]
        case .korean: ["AppleSDGothicNeo-" + step,old,new]
        }
    }
    private static func face(of font:UIFont) -> Typeface? {
        let name = font.fontName
        return name.hasPrefix("Newsreader") ? .heading : name.hasPrefix("InstrumentSans") ? .interface : name.hasPrefix("SourceSerif4") ? .reply : name.hasPrefix("JetBrainsMono") ? .code : nil
    }
    /// The same font in another weight or slant, for words in one script. Naming the weight, rather than asking for bold,
    /// is what makes Chinese follow.
    static func variant(_ font:UIFont,weight:CGFloat? = nil,italic:Bool = false,script:Script = .reader) -> UIFont {
        guard let face = face(of:font) else {
            var traits = font.fontDescriptor.symbolicTraits
            if let weight, weight >= 600 { traits.insert(.traitBold) }
            if italic { traits.insert(.traitItalic) }
            return traits == font.fontDescriptor.symbolicTraits ? font : font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor:$0,size:font.pointSize) } ?? font
        }
        let now = (CTFontCopyVariation(font as CTFont) as? [NSNumber:NSNumber])?[0x77676874]?.doubleValue ?? 400
        return face.make(font.pointSize,face == .heading ? min(500,weight ?? now) : weight ?? now,italic:italic,script:script)
    }

    private static func axis(_ weight:UIFont.Weight) -> CGFloat {
        switch weight.rawValue {
        case ..<0.1: 400
        case ..<0.27: 500
        case ..<0.35: 600
        default: 700
        }
    }
}

/// How the assistant's words are set. Dynamic Type still applies on top.
enum ReplyType {
    enum Face:String,CaseIterable { case serif, sans }
    static let changed = Notification.Name("display.replyType")
    static let steps = -2...2

    static var face:Face {
        get { UserDefaults.standard.string(forKey:"display.replyFace").flatMap(Face.init) ?? .serif }
        set { UserDefaults.standard.set(newValue.rawValue,forKey:"display.replyFace"); announce() }
    }
    static var step:Int {
        get { min(steps.upperBound,max(steps.lowerBound,UserDefaults.standard.integer(forKey:"display.replyStep"))) }
        set { UserDefaults.standard.set(newValue,forKey:"display.replyStep"); announce() }
    }
    static func font(_ size:CGFloat,face:Face = face) -> UIFont {
        // Instrument Sans runs a little larger than Source Serif at one size.
        (face == .serif ? Typeface.reply : .interface).font(size + [-2,-1,0,2,4.5][step + 2] - (face == .sans ? 0.5 : 0))
    }
    private static func announce() { NotificationCenter.default.post(name:changed,object:nil) }
}

extension UIFont.TextStyle {
    /// Apple's sizes at the default setting. Dynamic Type grows them from here.
    fileprivate var plan:(size:CGFloat,weight:UIFont.Weight,face:Typeface) {
        switch self {
        case .largeTitle, .extraLargeTitle, .extraLargeTitle2: (34,.regular,.heading)
        case .title1: (28,.regular,.heading)
        case .title2: (22,.medium,.heading)
        case .title3: (20,.medium,.heading)
        case .headline: (17,.semibold,.interface)
        case .callout: (16,.regular,.interface)
        case .subheadline: (15,.regular,.interface)
        case .footnote: (13,.regular,.interface)
        case .caption1: (12,.regular,.interface)
        case .caption2: (11,.regular,.interface)
        default: (17,.regular,.interface)
        }
    }
}

extension UIFont {
    static func face(ofSize size:CGFloat,weight:Weight = .regular) -> UIFont { Typeface.interface.font(size,weight) }
    static func digits(ofSize size:CGFloat,weight:Weight = .regular) -> UIFont { Typeface.interface.font(size,weight,digits:true) }
    static func code(ofSize size:CGFloat,weight:Weight = .regular) -> UIFont { Typeface.code.font(size,weight) }
    static func face(forTextStyle style:TextStyle,compatibleWith traits:UITraitCollection? = nil) -> UIFont {
        let plan = style.plan
        return UIFontMetrics(forTextStyle:style).scaledFont(for:plan.face.font(plan.size,plan.weight),compatibleWith:traits)
    }
    /// What the assistant writes.
    static func reply(compatibleWith traits:UITraitCollection? = nil) -> UIFont {
        UIFontMetrics(forTextStyle:.body).scaledFont(for:ReplyType.font(17.5),compatibleWith:traits)
    }
}

extension Font {
    private static func style(_ style:TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
    private static func weight(_ weight:Weight?) -> UIFont.Weight? {
        switch weight {
        case nil: nil
        case .medium?: .medium
        case .semibold?: .semibold
        case .bold?, .heavy?, .black?: .bold
        default: .regular
        }
    }
    private static func pick(_ design:Design?,_ fallback:Typeface) -> Typeface {
        switch design {
        case .serif?: .heading
        case .monospaced?: .code
        case .rounded?: .interface
        default: fallback
        }
    }

    static func face(_ text:TextStyle,design:Design? = nil,weight:Weight? = nil) -> Font {
        let style = style(text), plan = style.plan
        let font = pick(design,plan.face).font(plan.size,Self.weight(weight) ?? plan.weight)
        return Font(UIFontMetrics(forTextStyle:style).scaledFont(for:font))
    }
    static func face(_ text:TextStyle,_ weight:Weight) -> Font { face(text,weight:weight) }
    static func face(size:CGFloat,weight:Weight? = nil,design:Design? = nil) -> Font {
        Font(pick(design,.interface).font(size,Self.weight(weight) ?? .regular))
    }

    // These replace the system's styles of the same names throughout the app.
    static var largeTitle:Font { face(.largeTitle) }
    static var title:Font { face(.title) }
    static var title2:Font { face(.title2) }
    static var title3:Font { face(.title3) }
    static var headline:Font { face(.headline) }
    static var body:Font { face(.body) }
    static var callout:Font { face(.callout) }
    static var subheadline:Font { face(.subheadline) }
    static var footnote:Font { face(.footnote) }
    static var caption:Font { face(.caption) }
    static var caption2:Font { face(.caption2) }
}

extension UIButton.Configuration {
    /// The same configuration with titles in the app's type. A title that
    /// already names one of the app's fonts keeps it.
    var typed:Self {
        let change = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            let font = attributes.uiKit.font ?? .face(forTextStyle:.body)
            guard font.fontName.hasPrefix(".") else { return attributes }
            let traits = font.fontDescriptor.object(forKey:.traits) as? [UIFontDescriptor.TraitKey:Any]
            let weight = (traits?[.weight] as? NSNumber).map { UIFont.Weight(CGFloat(truncating:$0)) } ?? .regular
            attributes.uiKit.font = .face(ofSize:font.pointSize,weight:weight)
            return attributes
        }
        var copy = self
        copy.titleTextAttributesTransformer = change
        copy.subtitleTextAttributesTransformer = change
        return copy
    }
}

extension View {
    /// For the root of a hosted page, so text without a style is set in it too.
    func typed() -> some View { environment(\.font,.body).disclosureGroupStyle(OwnDisclosure()) }
}

extension Typeface {
    /// The parts UIKit draws by itself: bars, tabs, segments and field prompts.
    @MainActor static func dress() {
        let bar = UINavigationBar.appearance()
        bar.titleTextAttributes = [.font:UIFontMetrics(forTextStyle:.headline).scaledFont(for:.face(ofSize:17,weight:.semibold),maximumPointSize:24)]
        bar.largeTitleTextAttributes = [.font:UIFont.face(forTextStyle:.largeTitle)]
        for state in [UIControl.State.normal,.highlighted,.disabled] {
            UIBarButtonItem.appearance().setTitleTextAttributes([.font:UIFont.face(forTextStyle:.body)],for:state)
        }
        UITextField.appearance().font = .face(forTextStyle:.body)
        UITabBarItem.appearance().setTitleTextAttributes([.font:UIFont.face(ofSize:10.5,weight:.medium)],for:.normal)
        UISegmentedControl.appearance().setTitleTextAttributes([.font:UIFont.face(ofSize:14,weight:.medium)],for:.normal)
    }
}
