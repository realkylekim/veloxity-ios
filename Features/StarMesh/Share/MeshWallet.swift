import PassKit
import SwiftUI

/// The card in Apple Wallet. Apple opens only passes that are signed with a certificate, and that key must not lie in an app,
/// so the service of Veloxity makes the pass. It gets the name and the code on the card, once, after the person agreed.
@MainActor enum MeshWallet {
    private static let place = URL(string:"https://chat.veloxity.si/api/wallet/card")!
    private static var known:Bool?
    private static let net:URLSession = { let set = URLSessionConfiguration.ephemeral; set.timeoutIntervalForRequest = 20; set.httpShouldSetCookies = false; return .guarded(set) }()
    /// Whether passes can be signed now. Nothing about the card is sent for this.
    static func ready() async -> Bool {
        if let known { return known }
        guard PKPassLibrary.isPassLibraryAvailable(), PKAddPassesViewController.canAddPasses() else { return false }
        guard let (data,answer) = try? await net.data(for:URLRequest(url:place)), (answer as? HTTPURLResponse)?.statusCode == 200, let words = try? JSONDecoder().decode([String:Bool].self,from:data) else { return false }
        known = words["ready"] == true; return known!
    }
    static func pass(_ name:String,_ code:String,_ number:String) async throws -> PKPass {
        var ask = URLRequest(url:place); ask.httpMethod = "POST"; ask.setValue("application/json",forHTTPHeaderField:"Content-Type")
        ask.httpBody = try JSONEncoder().encode(["name":name,"code":code,"number":number])
        let (data,answer) = try await net.data(for:ask)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try PKPass(data:data)
    }
}
/// The page of Wallet that asks whether the pass should be added.
struct WalletPage:UIViewControllerRepresentable {
    let pass:PKPass, done:()->Void
    func makeCoordinator() -> End { End(done) }
    func makeUIViewController(context:Context) -> UIViewController { guard let page = PKAddPassesViewController(pass:pass) else { return UIViewController() }; page.delegate = context.coordinator; return page }
    func updateUIViewController(_ page:UIViewController,context:Context) {}
    @MainActor final class End:NSObject,@preconcurrency PKAddPassesViewControllerDelegate { let done:()->Void; init(_ done:@escaping ()->Void) { self.done = done }; func addPassesViewControllerDidFinish(_ page:PKAddPassesViewController) { done() } }
}
extension PKPass:@retroactive Identifiable { public var id:String { serialNumber } }
