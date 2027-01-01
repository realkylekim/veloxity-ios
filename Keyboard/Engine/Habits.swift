import Foundation

/// What must never be learned, whatever the settings say.
enum Sensitive {
    /// Fields that ask for a secret, an address or a number are typed in without learning.
    static func field(secure:Bool,content:String?,keyboard:Int) -> Bool {
        if secure { return true }
        let private_ = ["password","one-time","otp","credit","card","cvv","username","email","tel","url","postal","address","birth","ssn","flight","shipment"]
        if let content = content?.lowercased(), private_.contains(where:content.contains) { return true }
        // UIKeyboardType: numbersAndPunctuation, URL, numberPad, phonePad, email, decimalPad, asciiCapableNumberPad
        return [2,3,4,5,7,8,11].contains(keyboard)
    }
    /// Codes, numbers, links and anything that looks random.
    static func word(_ word:String) -> Bool {
        guard (1...24).contains(word.count), word.contains(where:\.isLetter) else { return true }
        if word.contains(where:{ $0.isNumber || "@/\\_:=+%#&$".contains($0) }) { return true }
        let letters = word.filter(\.isLetter)
        let inner = letters.dropFirst()
        let mixed = letters.allSatisfy(\.isASCII) && inner.contains(where:\.isUppercase) && inner.contains(where:\.isLowercase)
        if mixed { return true }
        // Eight or more ASCII letters without a vowel are not a word in any language with a list here.
        return letters.count >= 7 && letters.allSatisfy(\.isASCII) && !letters.lowercased().contains(where:"aeiouy".contains)
    }
    /// Text that asks for or gives a code. Nothing around it is learned.
    static func context(_ text:String) -> Bool {
        let tail = text.suffix(80).lowercased()
        return ["password","passcode","verification code","密碼","密码","驗證碼","验证码","パスワード","認証コード","비밀번호","인증번호","mot de passe","passwort","contraseña","senha","wachtwoord","كلمة المرور","סיסמה"].contains(where:tail.contains)
            || tail.range(of:#"\d{4,}\s*$"#,options:.regularExpression) != nil
    }
}

/// Words and pairs a person uses, kept in one small file on the device. Nothing
/// is recorded unless learning is on, and Incognito turns it off at once.
final class Habits:Preference,@unchecked Sendable {
    struct Record:Codable,Equatable {
        struct Word:Codable,Equatable { var count:Int; var last:Date }
        var words:[String:Word] = [:]
        var pairs:[String:Int] = [:]
        var emoji:[String:Int] = [:]
        var style = Style()
        var cleared = 0
    }
    /// How someone writes, as numbers. No sentence is ever stored.
    struct Style:Codable,Equatable {
        var sentences = 0, letters = 0, emoji = 0, exclamations = 0, questions = 0, lowercaseStarts = 0, endings = 0
        var summary:String? {
            guard sentences >= 12 else { return nil }
            var notes:[String] = []
            let average = letters / sentences
            notes.append(average < 24 ? "short sentences" : average > 90 ? "long, detailed sentences" : "medium-length sentences")
            if emoji * 4 > sentences { notes.append("emoji fairly often") } else if emoji == 0 { notes.append("no emoji") }
            if exclamations * 4 > sentences { notes.append("exclamation marks") }
            if lowercaseStarts * 2 > sentences { notes.append("lowercase sentence starts") }
            if endings * 3 < sentences { notes.append("often no final full stop") }
            return notes.joined(separator:", ")
        }
    }
    private let lock = NSLock()
    private var record = Record()
    private let url:URL?
    private var writing:DispatchWorkItem?
    private let queue = DispatchQueue(label:"si.veloxity.keyboard.habits",qos:.utility)
    static let limit = 3000

    init(_ url:URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf:url), let found = try? JSONDecoder().decode(Record.self,from:data) { record = found }
    }
    /// The shared folder needs Full Access to write. Without it the keyboard keeps its own copy.
    static func location(shared:Bool) -> URL? {
        let folder = shared ? KeyboardShare.folder : FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first
        if let folder { try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true) }
        return folder?.appending(path:"habits.json")
    }
    var snapshot:Record { lock.withLock { record } }
    var isEmpty:Bool { lock.withLock { record.words.isEmpty && record.pairs.isEmpty && record.emoji.isEmpty && record.style.sentences == 0 } }

    private static func pair(_ a:String,_ b:String) -> String { a + "\u{1f}" + b }
    func bonus(_ word:String,after previous:String?) -> Int {
        lock.withLock {
            var out = 0
            if let known = record.words[word] ?? record.words[word.lowercased()] { out += Int(700 * log2(1 + Double(known.count))) }
            if let previous, let count = record.pairs[Self.pair(previous.lowercased(),word.lowercased())] { out += Int(900 * log2(1 + Double(count))) }
            return min(out,5200)
        }
    }
    func next(_ previous:String,limit:Int) -> [String] {
        lock.withLock {
            let start = Self.pair(previous.lowercased(),"")
            return record.pairs.filter { $0.key.hasPrefix(start) && $0.value > 1 }.sorted { $0.value > $1.value }.prefix(limit).map { String($0.key.dropFirst(start.count)) }
        }
    }
    func knows(_ word:String) -> Bool { lock.withLock { (record.words[word.lowercased()]?.count ?? 0) > 1 } }

    func learn(_ word:String,after previous:String?,at date:Date = Date()) {
        guard !Sensitive.word(word) else { return }
        lock.withLock {
            let word = word.lowercased()
            record.words[word] = .init(count:min(200,(record.words[word]?.count ?? 0) + 1),last:date)
            if let previous, !Sensitive.word(previous) { record.pairs[Self.pair(previous.lowercased(),word),default:0] += 1 }
            if record.words.count > Self.limit {
                for (old,_) in record.words.sorted(by:{ ($0.value.count,$0.value.last) < ($1.value.count,$1.value.last) }).prefix(Self.limit / 6) { record.words[old] = nil }
            }
            if record.pairs.count > Self.limit * 2 {
                for (old,_) in record.pairs.sorted(by:{ $0.value < $1.value }).prefix(Self.limit / 3) { record.pairs[old] = nil }
            }
        }
        save()
    }
    func used(_ emoji:String) { lock.withLock { record.emoji[emoji,default:0] += 1 }; save() }
    func finished(_ sentence:String) {
        let text = sentence.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.count > 3, !Sensitive.context(text) else { return }
        lock.withLock {
            record.style.sentences += 1
            record.style.letters += text.count
            if text.unicodeScalars.contains(where:{ $0.properties.isEmojiPresentation }) { record.style.emoji += 1 }
            if text.contains(where:{ "!！".contains($0) }) { record.style.exclamations += 1 }
            if text.contains(where:{ "?？".contains($0) }) { record.style.questions += 1 }
            if text.first?.isLowercase == true { record.style.lowercaseStarts += 1 }
            if text.last.map({ ".。!?！？".contains($0) }) == true { record.style.endings += 1 }
        }
        save()
    }
    /// The other side may have changed the file while this one was not looking.
    func reload() {
        guard let url, let data = try? Data(contentsOf:url), let found = try? JSONDecoder().decode(Record.self,from:data) else { return }
        lock.withLock { record = found }
    }
    func forget(_ word:String) {
        lock.withLock {
            record.words[word] = nil
            let mark = "\u{1f}"
            record.pairs = record.pairs.filter { !$0.key.hasPrefix(word + mark) && !$0.key.hasSuffix(mark + word) }
        }
        write()
    }
    func clear(_ number:Int = 0) {
        lock.withLock { record = Record(); record.cleared = number }
        writing?.cancel()
        if number == 0 { if let url { try? FileManager.default.removeItem(at:url) } } else { write() }
    }
    private func save() {
        writing?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.write() }
        writing = work
        queue.asyncAfter(deadline:.now() + 2,execute:work)
    }
    func write() {
        guard let url, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        var place = url, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
    }
}
