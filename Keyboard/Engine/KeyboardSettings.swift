import Foundation

/// Everything a person can choose about the keyboard. The app writes it, and
/// the keyboard only reads it. Every field has a default that works alone.
struct KeyboardSettings:Codable,Equatable {
    enum Feature:String,Codable,CaseIterable { case prediction, proofread, voice, emoji, ask }
    enum Hand:String,Codable,CaseIterable { case both, left, right }
    enum Look:String,Codable,CaseIterable { case system, light, dark }
    enum Model:String,Codable,CaseIterable { case automatic, apple, local, provider }
    struct Phrase:Codable,Equatable,Identifiable { var id = UUID(); var shortcut:String; var text:String }

    var modes:[String] = KeyboardCatalog.suggested().map(\.id)
    var numberRow = false
    var hand = Hand.both
    var characterPreview = true
    var features = Set(Feature.allCases)
    var model = Model.automatic
    var cloudAllowed = false
    var dot = ""
    /// What the app may tell the keyboard about someone's days: calendar, weather, place, likes. All off until chosen.
    var shares = Set<String>()
    var predictions = true
    var autocorrect = true
    /// Words people use online, from the list that comes with the keyboard.
    var slang = true
    var autocapitalize = true
    var smartPunctuation = true
    var doubleSpacePeriod = true
    var glide = true
    var autoSwitch = true
    var phrases:[Phrase] = []
    var look = Look.system
    var sound = true
    var haptics = true
    var hapticStrength = 0.6
    /// Off until someone turns it on.
    var learns = false
    var learnsStyle = false
    var clipboard = false
    var incognito = false
    /// Search words may go to GIPHY. Off until someone turns it on.
    var giphy = false
    /// Raised by "Clear learning data". A keyboard that sees a new number empties its own store.
    var cleared = 0

    init() {}
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        func read<T:Decodable>(_ key:CodingKeys,_ value:inout T) { if let found = try? box.decode(T.self,forKey:key) { value = found } }
        read(.modes,&modes); read(.numberRow,&numberRow); read(.hand,&hand); read(.characterPreview,&characterPreview)
        // A feature that no longer exists must not turn the others back on.
        var names = Feature.allCases.map(\.rawValue)
        read(.features,&names); features = Set(names.compactMap(Feature.init)); read(.model,&model); read(.cloudAllowed,&cloudAllowed); read(.dot,&dot); read(.shares,&shares)
        read(.predictions,&predictions); read(.autocorrect,&autocorrect); read(.slang,&slang); read(.autocapitalize,&autocapitalize)
        read(.smartPunctuation,&smartPunctuation); read(.doubleSpacePeriod,&doubleSpacePeriod); read(.glide,&glide); read(.autoSwitch,&autoSwitch)
        read(.phrases,&phrases); read(.look,&look)
        read(.sound,&sound); read(.haptics,&haptics); read(.hapticStrength,&hapticStrength)
        read(.learns,&learns); read(.learnsStyle,&learnsStyle); read(.clipboard,&clipboard); read(.incognito,&incognito); read(.giphy,&giphy); read(.cleared,&cleared)
        modes = modes.filter { KeyboardCatalog.mode($0) != nil }
        if modes.isEmpty { modes = KeyboardCatalog.suggested().map(\.id) }
    }
    var active:[KeyboardMode] { modes.compactMap(KeyboardCatalog.mode) }
}

/// The folder the app and the keyboard share. It holds keyboard data only. The
/// health group stays out of the keyboard's reach.
enum KeyboardShare {
    static let group = "group.si.veloxity.chat.keyboard"
    private static let key = "keyboard.settings.v1"
    static var folder:URL? {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:group) else { return nil }
        let folder = root.appending(path:"Keyboard",directoryHint:.isDirectory)
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return folder
    }
    static var defaults:UserDefaults { UserDefaults(suiteName:group) ?? .standard }
    static func settings(_ store:UserDefaults = defaults) -> KeyboardSettings {
        guard let data = store.data(forKey:key), let found = try? JSONDecoder().decode(KeyboardSettings.self,from:data) else { return KeyboardSettings() }
        return found
    }
    static func save(_ settings:KeyboardSettings,_ store:UserDefaults = defaults) {
        if let data = try? JSONEncoder().encode(settings) { store.set(data,forKey:key) }
    }
    /// Someone the keyboard can ask. The app writes this list from its own Dots.
    struct Dot:Codable,Equatable,Identifiable { let id:String, name:String, instruction:String }
    static var dots:[Dot] {
        get { defaults.data(forKey:"keyboard.dots.v1").flatMap { try? JSONDecoder().decode([Dot].self,from:$0) } ?? [] }
        set { if let data = try? JSONEncoder().encode(newValue) { defaults.set(data,forKey:"keyboard.dots.v1") } }
    }
    /// When the keyboard last wrote here, which it can only do with Full Access.
    static var reported:Date? {
        get { defaults.object(forKey:"keyboard.reported") as? Date }
        set { defaults.set(newValue,forKey:"keyboard.reported") }
    }
    /// The app notes which engines are ready, so the keyboard never offers one that is not.
    static var engines:[String] {
        get { defaults.stringArray(forKey:"keyboard.engines.v1") ?? [] }
        set { defaults.set(newValue,forKey:"keyboard.engines.v1") }
    }
}
