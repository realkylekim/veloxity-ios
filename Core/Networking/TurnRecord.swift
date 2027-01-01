import Foundation

/// Something that was really done while an answer was being written. It is only made from what a tool returned.
struct TurnAct:Codable,Equatable,Identifiable,Sendable {
    enum State:String,Codable,Sendable { case done, declined, failed, undone }
    struct Line:Codable,Equatable,Sendable { var text:String; var detail = "" }
    var id = UUID()
    /// The kind of data it changed, such as calendar.
    var source:String
    var icon:String
    /// What happened, in the past tense.
    var title:String
    var lines:[Line] = []
    /// The day it is about, shown as a calendar leaf.
    var day:Date?
    /// Opens the thing itself, in its own app.
    var link:String?
    /// What is needed to put it back. Nil when that is not possible.
    var undo:[String:String]?
    var state = State.done
    var at = Date()
}

/// A place an answer drew on, and the passage that was read there.
struct TurnSource:Codable,Equatable,Identifiable,Sendable {
    enum Kind:String,Codable,Sendable { case web, library }
    var id:Int
    var kind:Kind
    var title:String
    /// The site, or the name of the library.
    var origin:String
    /// A web address, or the path of an article inside its library.
    var place:String
    var library:String?
    var language = ""
    /// The edition of a library, such as 2026-11.
    var edition = ""
    /// The words that support what was said. Used to find the place again.
    var passage = ""
    var published = ""
    var read = Date()
    /// The page reports its own findings, rather than repeating someone else's.
    var primary = false
}
