import UIKit

/// A place for longer work. One conversation leads it, and every task runs in
/// a thread of its own.
struct Project:Codable,Identifiable,Equatable {
    /// Something every task may read: a file, or a few words.
    struct Note:Codable,Identifiable,Equatable {
        var id = UUID()
        var title:String
        var text:String? = nil
        var file:LocalAttachment? = nil
    }
    struct Errand:Codable,Identifiable,Equatable {
        enum State:String,Codable { case waiting, running, done, failed, stopped }
        var id = UUID()
        var title:String
        var thread:UUID
        var state = State.waiting
        var created = Date()
        var problem:String? = nil
        /// Waits for a usage limit to pass.
        var resumeAt:Date? = nil
        var isOpen:Bool { state == .waiting || state == .running }
    }
    var id = UUID()
    var name:String
    var icon = Project.icons[0]
    var tint = TideTheme.AccentChoice.jade.rawValue
    var goal = ""
    var context:[Note] = []
    var pinned = true
    var unread = false
    var created = Date()
    var touched = Date()
    var lead:UUID? = nil
    var errands:[Errand] = []
    // Added later. A project saved before has none of these.
    var instructions:String?
    var leadModel:String?
    var taskModel:String?
    var place:Place?
    var resumes:Bool?
    var talks:Bool?
    var notifies:Bool?
    var warns:Bool?
    var archived:Bool?
    var spent:Spent?

    enum Place:String,Codable,CaseIterable { case automatic, device, cloud }
    /// Counted while the project works. Tokens are only known when the service reports them.
    struct Spent:Codable,Equatable { var tasks = 0; var messages = 0; var seconds = 0.0; var words = 0; var micros = 0 }

    static let icons = ["stack","house","phone","calendar","scribble","graduationcap","doc","globe",
                        "camera","card","mail","bookmark","person.2","spark",
                        "briefcase","cart","airplane","leaf","heart","music.note","hammer"]
    static let tints:[TideTheme.AccentChoice] = [.jade,.cobalt,.iris,.berry,.poppy,.saffron,.lagoon,.slate]
    static let limit = 80

    @MainActor mutating func spend(_ began:Date,_ answer:ProjectDesk.Answer,task:Bool) {
        var sum = spent ?? Spent()
        if task { sum.tasks += 1 } else { sum.messages += 1 }
        sum.seconds += Date().timeIntervalSince(began)
        sum.words += answer.text.split(whereSeparator:\.isWhitespace).count
        sum.micros += answer.micros
        spent = sum
    }
    var color:UIColor { (TideTheme.AccentChoice(rawValue:tint) ?? .jade).pigment.color }
    var open:Int { errands.filter(\.isOpen).count }
}

/// The lead answers in plain words and lists the work it hands out, one line
/// each. Everything from the first of those lines on is for the app.
struct ProjectBrief:Equatable {
    struct Job:Equatable { var title:String; var brief:String }
    static let most = 5
    var words = ""
    var jobs:[Job] = []
    /// Lines meant for another project.
    var letters:[(to:String,text:String)] = []
    static func == (a:Self,b:Self) -> Bool {
        a.words == b.words && a.jobs == b.jobs && a.letters.map(\.to) == b.letters.map(\.to) && a.letters.map(\.text) == b.letters.map(\.text)
    }
    private static func letter(_ line:String) -> (to:String,text:String)? {
        let bare = line.trimmingCharacters(in:CharacterSet(charactersIn:"-*• ").union(.whitespaces))
        guard bare.hasPrefix("TELL:") else { return nil }
        let parts = bare.dropFirst(5).split(separator:"|",maxSplits:1).map { $0.trimmingCharacters(in:.whitespaces) }
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty ? (parts[0],parts[1]) : nil
    }

    private static let sign = "TASK:"
    private static func task(_ line:String) -> String? {
        let bare = line.drop { $0.isWhitespace || "-*•#>.)".contains($0) || $0.isNumber }
        for sign in [Self.sign,"TASK**:","TASK：","TASK :"] where bare.hasPrefix(sign) {
            return bare.dropFirst(sign.count).trimmingCharacters(in:CharacterSet(charactersIn:"* ").union(.whitespaces))
        }
        return nil
    }
    /// What the person may see while the answer is still arriving.
    static func shown(_ raw:String) -> String {
        var kept:[String] = []
        let lines = raw.components(separatedBy:"\n")
        for (index,line) in lines.enumerated() {
            if task(line) != nil || letter(line) != nil { break }
            let bare = line.trimmingCharacters(in:CharacterSet(charactersIn:"-*•# ").union(.whitespaces))
            // The last line may be the start of a task that is not complete yet.
            if index == lines.count - 1, !bare.isEmpty, sign.hasPrefix(bare) || "TELL:".hasPrefix(bare) || bare.hasPrefix("TELL:") { break }
            kept.append(line)
        }
        return kept.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
    }
    init(_ raw:String) {
        words = Self.shown(raw + "\n")
        for line in raw.components(separatedBy:"\n") {
            if let letter = Self.letter(line) { letters.append(letter); continue }
            if let task = Self.task(line) {
                let parts = task.split(separator:"|",maxSplits:1).map { $0.trimmingCharacters(in:CharacterSet(charactersIn:"* ").union(.whitespaces)) }
                guard let first = parts.first, !first.isEmpty else { continue }
                let brief = parts.count > 1 && !parts[1].isEmpty ? parts[1] : first
                jobs.append(Job(title:first.count > 60 ? String(first.prefix(59)) + "…" : first,brief:brief))
            } else if !jobs.isEmpty {
                jobs[jobs.count - 1].brief += "\n" + line
            }
        }
        for index in jobs.indices { jobs[index].brief = jobs[index].brief.trimmingCharacters(in:.whitespacesAndNewlines) }
        if jobs.count > Self.most { jobs = Array(jobs.prefix(Self.most)) }
    }

    /// The part of a finished answer that goes back to the main conversation.
    static func digest(_ answer:String) -> String {
        let text = answer.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.count > 700 else { return text }
        var result = ""
        for part in text.components(separatedBy:"\n\n") {
            let clean = part.trimmingCharacters(in:.whitespacesAndNewlines)
            if clean.isEmpty || clean.hasPrefix("#") && !clean.contains("\n") { continue }
            if result.isEmpty { result = clean.count > 600 ? String(clean.prefix(599)) + "…" : clean }
            else if result.count < 80, clean.count < 400 { result += "\n\n" + clean }
            else { break }
        }
        return result.isEmpty ? String(text.prefix(599)) + "…" : result
    }
}

extension LocalThread {
    static let leadRole = "lead", errandRole = "errand", crewRole = "crew"
    /// Kept inside its project and out of the ordinary conversation lists.
    var belongsToDesk:Bool { desk != nil }
}

enum ProjectFile {
    private static func url(_ archive:ChatArchive) -> URL { archive.folder.appendingPathComponent("projects.json") }
    static func load(in archive:ChatArchive) throws -> [Project] {
        let url = url(archive)
        guard FileManager.default.fileExists(atPath:url.path) else { return [] }
        return try JSONDecoder().decode([Project].self,from:Data(contentsOf:url))
    }
    static func save(_ projects:[Project],in archive:ChatArchive) throws {
        ChatArchive.writeLock.lock()
        defer { ChatArchive.writeLock.unlock() }
        try JSONEncoder().encode(projects).write(to:url(archive),options:[.atomic,.completeFileProtection])
        archive.backup?.schedule()
    }
}
