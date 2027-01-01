import Foundation

/// A keyboard cannot use the microphone, and it has no memory for a downloaded
/// model. For those it leaves a note in the shared folder and opens the app.
/// The app does the work in front of the person, leaves the answer, and the
/// keyboard finds it when they come back. Nothing runs in the background.
struct Handoff:Codable,Equatable {
    enum Work:Codable,Equatable { case write(WritingTask), dictate(language:String), settings }
    enum State:Codable,Equatable { case waiting, done([String]), answered(KeyboardAnswer), failed(String) }
    let id:UUID
    let work:Work
    let created:Date
    var state = State.waiting
    static let life:TimeInterval = 600

    init(_ work:Work,id:UUID = UUID(),created:Date = Date()) { self.work = work; self.id = id; self.created = created }
    /// Only the number travels in the link. The words stay in the file.
    var link:URL { URL(string:"veloxity://keyboard/" + id.uuidString)! }
    static func id(_ url:URL) -> UUID? {
        guard url.scheme == "veloxity", url.host == "keyboard" else { return nil }
        return UUID(uuidString:url.lastPathComponent)
    }

    private static func file(_ folder:URL?) -> URL? { (folder ?? KeyboardShare.folder)?.appending(path:"handoff.json") }
    @discardableResult func save(in folder:URL? = nil) -> Bool {
        guard let url = Self.file(folder), let data = try? JSONEncoder().encode(self) else { return false }
        do { try data.write(to:url,options:[.atomic,.completeFileProtection]) } catch { return false }
        return true
    }
    static func current(in folder:URL? = nil,now:Date = Date()) -> Handoff? {
        guard let url = file(folder), let data = try? Data(contentsOf:url), let found = try? JSONDecoder().decode(Handoff.self,from:data) else { return nil }
        guard now.timeIntervalSince(found.created) < life else { clear(in:folder); return nil }
        return found
    }
    static func clear(in folder:URL? = nil) { if let url = file(folder) { try? FileManager.default.removeItem(at:url) } }
}
