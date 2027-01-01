import Foundation

/// A model on somebody else's device nearby, borrowed for the conversations here. StarMesh fills this in; the runtime
/// only knows that it can ask. Only the conversation goes there: no memories, files, health or other things of the person.
enum NearbyModel {
    struct Loan:Sendable { let name:String, owner:String; var peerID:String?; let ask:@Sendable (_ rules:String,_ history:[String],_ prompt:String,_ limit:Int,_ update:@escaping AppleModel.Update) async throws -> String }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held:Loan?
    static var loan:Loan? { get { lock.withLock { held } } set { lock.withLock { held = newValue }; DispatchQueue.main.async { NotificationCenter.default.post(name:IntelligencePolicy.changed,object:nil) } } }
    static var on:Bool { loan != nil }
    static let rules = "You are a helpful assistant. Answer in the language of the last message. Be clear and brief."
}
