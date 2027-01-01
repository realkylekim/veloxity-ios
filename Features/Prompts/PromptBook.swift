import Foundation

/// The prompts that come with the app, and the ones a person writes.
struct PromptBook:Decodable {
    struct Group:Decodable,Identifiable,Hashable { let id:String; let title:[String:String]; var name:String { PromptBook.pick(title).text } }
    struct Prompt:Codable,Identifiable,Hashable {
        let id:String
        let group:String
        let title:[String:String]
        let text:[String:String]
        var name:String { PromptBook.pick(title).text }
        /// The words of the prompt. Prompts are written in English and Chinese. In any other language the English one is
        /// used, with a line that asks for an answer in the person's own language.
        var words:String {
            let found = PromptBook.pick(text)
            guard !found.own, group != PromptBook.mine else { return found.text }
            let tongue = Locale(identifier:"en").localizedString(forLanguageCode:PromptBook.language) ?? PromptBook.language
            return found.text + "\n\nAnswer in \(tongue)."
        }
        var borrowed:Bool { group != PromptBook.mine && !PromptBook.pick(text).own }
        func matches(_ query:String) -> Bool {
            [name,words,title["en"] ?? "",text["en"] ?? ""].contains { $0.localizedStandardContains(query) }
        }
    }
    let groups:[Group]
    let prompts:[Prompt]
    static let mine = "mine"

    static let shared:PromptBook = {
        guard let url = Bundle.main.url(forResource:"Prompts",withExtension:"json"),let data = try? Data(contentsOf:url),
              let book = try? JSONDecoder().decode(PromptBook.self,from:data) else { return PromptBook(groups:[],prompts:[]) }
        return book
    }()

    static var language:String { Bundle.main.preferredLocalizations.first ?? "en" }
    /// The words for the app's language, and whether they are in that language.
    static func pick(_ words:[String:String],language:String = PromptBook.language) -> (text:String,own:Bool) {
        let code = language.hasPrefix("zh") && !language.hasPrefix("zh-Hans") && !language.hasPrefix("zh-CN") ? "zh-Hant" : language.hasPrefix("zh") ? "zh-Hans" : language
        if let text = words[code] ?? words.first(where:{ code.hasPrefix($0.key) })?.value { return (text,true) }
        return (words["en"] ?? "",false)
    }

    /// A prompt cut at its blanks, so that each can be filled in.
    enum Piece:Equatable { case words(String), blank(Int,String) }
    static func pieces(_ text:String) -> [Piece] {
        var result:[Piece] = [], rest = text[...], count = 0
        while let match = rest.firstMatch(of:/\[([^\[\]\n]{1,80})\](?!\()/) {
            if match.range.lowerBound > rest.startIndex { result.append(.words(String(rest[..<match.range.lowerBound]))) }
            result.append(.blank(count,String(match.1)))
            count += 1
            rest = rest[match.range.upperBound...]
        }
        if !rest.isEmpty { result.append(.words(String(rest))) }
        return result
    }
    /// A blank that is left empty stays in its brackets, so the person sees it in the message box.
    static func fill(_ text:String,_ values:[Int:String]) -> String {
        pieces(text).map { piece in
            switch piece {
            case .words(let words): return words
            case .blank(let index,let name):
                let value = (values[index] ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                return value.isEmpty ? "[\(name)]" : value
            }
        }.joined()
    }
}

/// Device-wide favourites and prompts. Encrypted iCloud copies require device-data opt-in.
@MainActor @Observable final class PromptShelf {
    private(set) var favorites:Set<String>
    private(set) var own:[PromptBook.Prompt]
    private let store:UserDefaults
    init(store:UserDefaults = .standard) {
        self.store = store
        favorites = Set(store.stringArray(forKey:"prompts.favorites") ?? [])
        own = store.data(forKey:"prompts.own").flatMap { try? JSONDecoder().decode([PromptBook.Prompt].self,from:$0) } ?? []
    }
    func star(_ prompt:PromptBook.Prompt) {
        if favorites.remove(prompt.id) == nil { favorites.insert(prompt.id) }
        store.set(favorites.sorted(),forKey:"prompts.favorites")
        if store === UserDefaults.standard { ICloudBackup.deviceDataChanged() }
    }
    func write(_ name:String,_ words:String,over old:PromptBook.Prompt? = nil) {
        let fresh = PromptBook.Prompt(id:old.flatMap { $0.group == PromptBook.mine ? $0.id : nil } ?? UUID().uuidString,group:PromptBook.mine,title:["en":name],text:["en":words])
        if let index = own.firstIndex(where:{ $0.id == fresh.id }) { own[index] = fresh } else { own.insert(fresh,at:0) }
        save()
    }
    func remove(_ prompt:PromptBook.Prompt) {
        own.removeAll { $0.id == prompt.id }
        if favorites.remove(prompt.id) != nil { store.set(favorites.sorted(),forKey:"prompts.favorites") }
        save()
    }
    private func save() {
        store.set(try? JSONEncoder().encode(own),forKey:"prompts.own")
        if store === UserDefaults.standard { ICloudBackup.deviceDataChanged() }
    }

    /// What the page lists, in the order of the book. A search looks through everything.
    func sections(_ query:String,_ group:String?,book:PromptBook = .shared) -> [(id:String,name:String,prompts:[PromptBook.Prompt])] {
        let query = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let all = own + book.prompts
        if !query.isEmpty {
            let hits = all.filter { $0.matches(query) }
            // A match in the title comes first.
            let sorted = hits.filter { $0.name.localizedStandardContains(query) } + hits.filter { !$0.name.localizedStandardContains(query) }
            return sorted.isEmpty ? [] : [("found","",sorted)]
        }
        if group == "favorites" {
            let kept = all.filter { favorites.contains($0.id) }
            return kept.isEmpty ? [] : [("favorites","",kept)]
        }
        var result:[(id:String,name:String,prompts:[PromptBook.Prompt])] = []
        if group == nil || group == PromptBook.mine, !own.isEmpty { result.append((PromptBook.mine,L10n.string("Your prompts",table:.common),own)) }
        for item in book.groups where group == nil || group == item.id { result.append((item.id,item.name,book.prompts.filter { $0.group == item.id })) }
        return result
    }
}
