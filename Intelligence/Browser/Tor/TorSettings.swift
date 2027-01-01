import Foundation
import Security

/// How Tor gets out of a network that blocks it.
struct TorSettings:Codable,Equatable,Sendable {
    enum Bridges:String,Codable,CaseIterable,Sendable { case none, obfs4, snowflake, meek, custom }
    var bridges = Bridges.none
    /// Bridge lines as they were pasted, one on each line.
    var lines = ""
    /// Kept separately from the built-in lists, newer than the app.
    var fresh:[String:[String]] = [:]

    struct Proxy:Codable,Equatable,Sendable {
        enum Kind:String,Codable,CaseIterable,Sendable { case off, https, socks4, socks5 }
        var kind = Kind.off
        var host = "", port = 1080, user = ""
        /// The password is in the keychain.
        var ready:Bool { kind != .off && !host.isEmpty && (1...65535).contains(port) }
        /// In the form a bridge transport takes. SOCKS4 has no place for a password.
        func address(_ word:String) -> String {
            guard ready else { return "" }
            var parts = URLComponents()
            parts.scheme = switch kind { case .https: "http"; case .socks4: "socks4a"; default: "socks5" }
            parts.host = host; parts.port = port
            if !user.isEmpty { parts.user = user; if kind != .socks4, !word.isEmpty { parts.password = word } }
            return parts.string ?? ""
        }
    }
    var proxy = Proxy()

    init() {}
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        bridges = (try? box.decodeIfPresent(Bridges.self,forKey:.bridges)) ?? .none
        lines = (try? box.decodeIfPresent(String.self,forKey:.lines)) ?? ""
        fresh = (try? box.decodeIfPresent([String:[String]].self,forKey:.fresh)) ?? [:]
        proxy = (try? box.decodeIfPresent(Proxy.self,forKey:.proxy)) ?? Proxy()
    }
    private static let key = "tor.settings"
    static func load(_ store:UserDefaults = .standard) -> Self { store.data(forKey:key).flatMap { try? JSONDecoder().decode(Self.self,from:$0) } ?? Self() }
    func save(_ store:UserDefaults = .standard) { store.set(try? JSONEncoder().encode(self),forKey:Self.key) }

    // MARK: Bridges

    static let builtIn:[String:[String]] = Bundle.main.url(forResource:"tor-bridges",withExtension:"json").flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([String:[String]].self,from:$0) } ?? [:]
    var chosen:[Bridge] {
        switch bridges {
        case .none: []
        case .custom: Self.read(lines).good
        default: (fresh[bridges.rawValue] ?? Self.builtIn[bridges.rawValue] ?? []).compactMap(Bridge.init)
        }
    }
    static func read(_ text:String) -> (good:[Bridge],bad:[String]) {
        var good:[Bridge] = [], bad:[String] = []
        for row in text.split(whereSeparator:\.isNewline).map({ $0.trimmingCharacters(in:.whitespaces) }) where !row.isEmpty && !row.hasPrefix("#") {
            if let one = Bridge(row) { if !good.contains(one) { good.append(one) } } else { bad.append(row) }
        }
        return (good,bad)
    }
    struct Bridge:Equatable,Sendable {
        /// Empty for a plain bridge, which Tor reaches by itself.
        let transport:String
        let line:String
        static let transports:Set<String> = ["obfs4","meek_lite","webtunnel","snowflake"]
        init?(_ text:String) {
            var text = text
            if text.lowercased().hasPrefix("bridge ") { text = String(text.dropFirst(7)).trimmingCharacters(in:.whitespaces) }
            // Nothing in a line may end it and begin another command.
            guard text.count < 2000, !text.contains(where:{ $0 == "\"" || $0 == "\\" || $0.isNewline || $0.asciiValue.map { $0 < 32 } ?? true }) else { return nil }
            var words = text.split(separator:" ").map(String.init)
            guard let first = words.first else { return nil }
            if first.contains(":") { transport = "" }
            else {
                let name = first.lowercased() == "meek" ? "meek_lite" : first.lowercased()
                guard Self.transports.contains(name) else { return nil }
                transport = name; words[0] = name; words = [name] + words.dropFirst()
            }
            let rest = transport.isEmpty ? words[...] : words.dropFirst()
            guard let place = rest.first, let cut = place.lastIndex(of:":"), let port = Int(place[place.index(after:cut)...]), (1...65535).contains(port) else { return nil }
            let host = place[..<cut].trimmingCharacters(in:.init(charactersIn:"[]"))
            guard Wall.Address(host) != nil else { return nil }
            let after = rest.dropFirst()
            if let print = after.first, !print.contains("="), print.wholeMatch(of:/\$?[0-9A-Fa-f]{40}/) == nil { return nil }
            func has(_ name:String) -> Bool { after.contains { $0.hasPrefix(name + "=") } }
            switch transport {
            case "obfs4": guard has("cert") || has("node-id") else { return nil }
            case "webtunnel","meek_lite","snowflake": guard has("url") || has("sqsqueue") else { return nil }
            default: break
            }
            line = words.joined(separator:" ")
        }
    }

    // MARK: The orders for Tor

    /// `doors` says where each transport listens on this device.
    func orders(doors:[String:String],word:String) -> [String] {
        var orders = ["RESETCONF UseBridges Bridge ClientTransportPlugin Socks4Proxy Socks5Proxy Socks5ProxyUsername Socks5ProxyPassword HTTPSProxy HTTPSProxyAuthenticator"]
        func quote(_ text:String) -> String { "\"" + text.replacing("\\",with:"\\\\").replacing("\"",with:"\\\"") + "\"" }
        let bridges = chosen.filter { $0.transport.isEmpty || doors[$0.transport] != nil }
        if !bridges.isEmpty {
            var line = "SETCONF"
            for name in Set(bridges.map(\.transport)).sorted() where !name.isEmpty { line += " ClientTransportPlugin=" + quote("\(name) socks5 \(doors[name]!)") }
            for one in bridges { line += " Bridge=" + quote(one.line) }
            orders.append(line + " UseBridges=1")
        }
        // A transport goes through the proxy by itself. Tor needs it when it makes the connection.
        if proxy.ready, bridges.isEmpty || bridges.contains(where:{ $0.transport.isEmpty }) {
            let place = quote((proxy.host.contains(":") ? "[\(proxy.host)]" : proxy.host) + ":\(proxy.port)")
            switch proxy.kind {
            case .off: break
            case .https: orders.append("SETCONF HTTPSProxy=\(place)" + (proxy.user.isEmpty ? "" : " HTTPSProxyAuthenticator=" + quote(proxy.user + ":" + word)))
            case .socks4: orders.append("SETCONF Socks4Proxy=\(place)")
            case .socks5: orders.append("SETCONF Socks5Proxy=\(place)" + (proxy.user.isEmpty ? "" : " Socks5ProxyUsername=" + quote(proxy.user) + " Socks5ProxyPassword=" + quote(word.isEmpty ? " " : word)))
            }
        }
        return orders
    }

    // MARK: The password of the proxy

    private static var match:[String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"si.veloxity.network.proxy.v1",kSecAttrAccount as String:"front",kSecAttrSynchronizable as String:false] }
    static var word:String {
        get {
            var ask = match, value:CFTypeRef?
            ask[kSecReturnData as String] = true
            return SecItemCopyMatching(ask as CFDictionary,&value) == errSecSuccess ? String(decoding:value as? Data ?? Data(),as:UTF8.self) : ""
        }
        set {
            SecItemDelete(match as CFDictionary)
            guard !newValue.isEmpty else { return }
            SecItemAdd(match.merging([kSecValueData as String:Data(newValue.utf8),kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary,nil)
        }
    }

    /// Asks the Tor Project for its current public bridges. Only when the person presses the button.
    static func refresh() async throws -> [String:[String]] {
        let (data,answer) = try await URLSession.guarded.data(from:URL(string:"https://bridges.torproject.org/moat/circumvention/builtin")!)
        guard (answer as? HTTPURLResponse)?.statusCode == 200, data.count < 200_000, let all = try? JSONDecoder().decode([String:[String]].self,from:data) else { throw URLError(.badServerResponse) }
        let kept = all.filter { ["obfs4","snowflake","meek"].contains($0.key) }.mapValues { rows in rows.filter { Bridge($0) != nil } }.filter { !$0.value.isEmpty }
        guard !kept.isEmpty else { throw URLError(.cannotParseResponse) }
        return kept
    }
}
