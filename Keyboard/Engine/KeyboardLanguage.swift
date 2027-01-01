import Foundation

/// What a language needs from a keyboard. The data is in `Layouts.json`, and the
/// languages are the ones the bundle is localized in. A language added to the
/// app gets a keyboard without a change here.
struct KeyboardLayout:Decodable,Equatable {
    struct Method:Decodable,Equatable {
        enum Engine:String,Decodable { case alphabet, bopomofo, pinyin, jyutping, cangjie, quick, kana, romaji, hangul }
        let id:String
        let engine:Engine
        var rows:[String]? = nil
        var flick:[[String]]? = nil
        var shifted:[String:String]? = nil
    }
    struct Symbols:Decodable,Equatable { let digits:String, symbols:[String], more:[String] }
    enum Variants:Decodable,Equatable {
        case letters(String), words([String])
        init(from decoder:Decoder) throws {
            let box = try decoder.singleValueContainer()
            if let list = try? box.decode([String].self) { self = .words(list) } else { self = .letters(try box.decode(String.self)) }
        }
        var all:[String] {
            switch self { case .letters(let text): text.unicodeScalars.map(String.init); case .words(let list): list }
        }
    }
    var regions:[String]
    var rtl:Bool? = nil
    var lexicon:[String:String]
    var methods:[Method]
    var first:[String:String]? = nil
    var variants:[String:Variants]
    var symbols:Symbols
    var digitsBy:[String:String]? = nil
    var stops:String
    var quotes:[String]? = nil
    var spacedStops:String? = nil
}

/// One keyboard a person can switch to: a language, its region and a way to type it.
struct KeyboardMode:Hashable,Identifiable {
    let language:String
    let region:String
    let method:String
    var id:String { region + "/" + method }

    var layout:KeyboardLayout { KeyboardCatalog.layout(language) }
    var input:KeyboardLayout.Method { layout.methods.first { $0.id == method } ?? layout.methods[0] }
    var isRightToLeft:Bool { layout.rtl == true }
    var lexiconName:String? { layout.lexicon[region] ?? layout.lexicon["*"] }
    var digits:String { layout.digitsBy?[region] ?? layout.symbols.digits }
    /// Written without spaces between words.
    var isDense:Bool { language.hasPrefix("zh") || language.hasPrefix("ja") }
    var composes:Bool { input.engine != .alphabet }
    var isHongKong:Bool { region.hasSuffix("-HK") }
    var name:String { Locale(identifier:region).localizedString(forIdentifier:region) ?? region }
    /// What the space bar says: the language, or the way it is typed when there are several.
    var short:String {
        switch input.engine {
        case .bopomofo: "注音"
        case .cangjie: "倉頡"
        case .quick: "速成"
        case .jyutping: "粵拼"
        case .pinyin: "拼音"
        case .kana: "かな"
        case .romaji: "ローマ字"
        default: Locale(identifier:region).localizedString(forLanguageCode:language)?.capitalized(with:Locale(identifier:region)) ?? language
        }
    }
    var badge:String {
        switch input.engine {
        case .bopomofo: "注"
        case .cangjie: "倉"
        case .quick: "速"
        case .jyutping: "粵"
        case .pinyin: "拼"
        case .kana: "あ"
        case .romaji: "ロ"
        case .hangul: "한"
        case .alphabet: String(language.prefix(2)).uppercased()
        }
    }
}

enum KeyboardCatalog {
    static let layouts:[String:KeyboardLayout] = {
        guard let url = LexiconStore.url("Layouts","json"), let data = try? Data(contentsOf:url) else { return [:] }
        return (try? JSONDecoder().decode([String:KeyboardLayout].self,from:data)) ?? [:]
    }()

    /// Read from the bundle, so it always matches the languages the app ships.
    static let languages:[String] = languages(in:LexiconStore.bundle)
    static func languages(in bundle:Bundle) -> [String] {
        var seen = Set<String>()
        return bundle.localizations.filter { $0 != "Base" }.map(key).filter { seen.insert($0).inserted }.sorted()
    }

    /// `zh-Hant-TW` finds `zh-Hant`, `pt-BR` finds `pt`. The rest keep their language code.
    static func key(_ locale:String) -> String {
        var parts = locale.replacingOccurrences(of:"_",with:"-").split(separator:"-").map(String.init)
        if parts.first == "zh", !parts.contains("Hant"), !parts.contains("Hans") {
            parts = ["zh",parts.contains(where:{ ["TW","HK","MO"].contains($0) }) ? "Hant" : "Hans"]
        }
        while !parts.isEmpty {
            let name = parts.joined(separator:"-")
            if layouts[name] != nil { return name }
            parts.removeLast()
        }
        return Locale(identifier:locale).language.languageCode?.identifier ?? locale
    }

    static func layout(_ language:String) -> KeyboardLayout { layouts[language] ?? fallback(language) }

    /// A language without an entry still gets every letter it is written with:
    /// the usual rows, and the remaining letters behind the closest key.
    static func fallback(_ language:String) -> KeyboardLayout {
        let locale = Locale(identifier:language)
        let digits = "1234567890"
        let symbols = KeyboardLayout.Symbols(digits:digits,symbols:["-/:;()$&@\"",".,?!'"],more:["[]{}#%^*+=","_\\|~<>€£¥•",".,?!'"])
        let letters = (locale as NSLocale).object(forKey:.exemplarCharacterSet) as? CharacterSet ?? .lowercaseLetters
        let scalars = (0x61...0x2FFF).compactMap(UnicodeScalar.init).filter { letters.contains($0) && $0.properties.isAlphabetic && !$0.properties.isUppercase }.map(String.init)
        let rtl = locale.language.characterDirection == .rightToLeft
        let latin = scalars.contains("a") && scalars.contains("e")
        var variants:[String:KeyboardLayout.Variants] = [:]
        var rows = ["qwertyuiop","asdfghjkl","zxcvbnm"]
        if latin {
            let plain = Set(rows.joined().map(String.init))
            for (base,group) in Dictionary(grouping:scalars.filter { !plain.contains($0) },by:{ String($0.decomposedStringWithCanonicalMapping.prefix(1).unicodeScalars.first!) }) {
                variants[plain.contains(base) ? base : "e"] = .words(group)
            }
        } else if !scalars.isEmpty {
            let size = max(8,(scalars.count + 2) / 3)
            rows = stride(from:0,to:scalars.count,by:size).map { scalars[$0..<min(scalars.count,$0 + size)].joined() }
        }
        return KeyboardLayout(regions:[language],rtl:rtl,lexicon:[:],methods:[.init(id:"letters",engine:.alphabet,rows:rows)],
                              variants:variants,symbols:symbols,stops:".,?!'")
    }

    static func regions(_ language:String) -> [String] { layout(language).regions }
    static func modes(_ language:String) -> [KeyboardMode] {
        let layout = layout(language)
        return layout.regions.flatMap { region in layout.methods.map { KeyboardMode(language:language,region:region,method:$0.id) } }
    }
    static func mode(_ id:String) -> KeyboardMode? {
        let parts = id.split(separator:"/").map(String.init)
        guard parts.count == 2 else { return nil }
        let language = key(parts[0]), layout = layout(language)
        guard layout.regions.contains(parts[0]), layout.methods.contains(where:{ $0.id == parts[1] }) else { return nil }
        return KeyboardMode(language:language,region:parts[0],method:parts[1])
    }
    /// The usual way to type a language in a region.
    static func usual(_ locale:String) -> KeyboardMode? {
        let language = key(locale)
        guard languages.contains(language) else { return nil }
        let layout = layout(language)
        let country = Locale(identifier:locale).region?.identifier
        let region = layout.regions.first { $0 == locale } ?? layout.regions.first { country != nil && Locale(identifier:$0).region?.identifier == country } ?? layout.regions[0]
        return KeyboardMode(language:language,region:region,method:layout.first?[region] ?? layout.methods[0].id)
    }
    /// What someone gets before choosing: the languages of the phone, and English to fall back on.
    static func suggested(_ preferred:[String] = Locale.preferredLanguages) -> [KeyboardMode] {
        var seen = Set<String>()
        let found = (preferred + ["en-US"]).compactMap(usual).filter { seen.insert($0.language).inserted }
        return Array(found.prefix(4))
    }
}

/// The way a region writes a character.
enum RegionalForms {
    static func convert(_ text:String,_ table:[String:String]) -> String {
        guard !table.isEmpty else { return text }
        let letters = Array(text)
        return String(letters.enumerated().map { index,c in
            // 著 stays in 著名 and 顯著, and becomes 着 in 看着.
            if c == "著", (index + 1 < letters.count && "名作稱述書錄者".contains(letters[index + 1])) || (index > 0 && "顯名原編卓巨土專論譯遺合".contains(letters[index - 1])) || letters.count == 1 { return c }
            return table[String(c)]?.first ?? c
        })
    }
}
