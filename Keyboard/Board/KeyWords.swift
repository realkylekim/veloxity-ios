import Foundation

/// Words on the keyboard, in the language of the phone.
enum KeyWords {
    static func say(_ key:String) -> String { L10n.string(key,table:.keyboard) }
    static func say(_ key:String,_ values:CVarArg...) -> String { String(format:say(key),locale:Locale.current,arguments:values) }
}
