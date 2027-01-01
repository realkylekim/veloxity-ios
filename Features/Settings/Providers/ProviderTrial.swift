#if DEBUG
import UIKit

/// Opens one page of Providers right after the start. Launch the app with DOT_ROOM=usage, or home, to see it.
@MainActor enum ProviderTrial {
    static func start() {
        guard let name = ProcessInfo.processInfo.environment["DOT_ROOM"] else { return }
        Task {
            try? await Task.sleep(for:.seconds(1.5))
            func top() -> UIViewController? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow || $0.rootViewController != nil }?.rootViewController }.first }
            for _ in 0..<20 where top() == nil { try? await Task.sleep(for:.seconds(0.3)) }
            guard let root = top() else { print("room: no window"); return }
            let first = ProviderStore.shared.state.providers.first?.id
            let room:AIRoom? = switch name {
            case "add": .add; case "nearby": .nearby; case "models": .models; case "choices": .choices; case "task": .task(.chat); case "rule": .rule(nil)
            case "dots": .dots; case "dot": .dot(PersonalSettings.main,BotProfile.current.name); case "several": .several; case "usage": .usage; case "privacy": .privacy; case "journal": .journal
            case "shield": .shield; case "lab": .shieldLab; case "kinds": .shieldKinds; case "words": .shieldWords; case "trusted": .shieldTrusted; case "each": .shieldEach; case "covered": .shieldActivity; case "maps": .shieldMaps
            case "builder": .builder(nil); case "openai": .service("openai"); case "ollama": .service("ollama")
            case "provider": first.map { .provider($0) }; case "keys": first.map { .keys($0) }; case "test": first.map { .test($0) }; case "access": first.map { .access($0) }
            default: nil
            }
            if ["move","consent"].contains(name) {
                var one = AIProvider(); one.name = "Anthropic"; one.service = "anthropic"; one.base = "https://api.anthropic.com"
                if name == "move" { print("move",await AIConsent.shared.moves(to:one,from:.device)) } else { print("consent",await AIConsent.shared.ask(.init(provider:one,parts:[.init(message:0,part:0,kinds:[.photos,.memories])]),conversation:nil)) }
                return
            }
            if name == "intro" { UserDefaults.standard.removeObject(forKey:ShieldRoom.met); ShieldRoom.introduce(root); return }
            if let room, ["shield","lab","kinds","words","trusted","each","covered","maps"].contains(name) { ShieldRoom.show(root,at:name == "shield" ? nil : room); return }
            if name == "hub" { ModelHub.show(root); return }
            if name == "pick" { ProvidersRoom.pick(root) } else { ProvidersRoom.show(root,at:room) }
        }
    }
}
#endif
