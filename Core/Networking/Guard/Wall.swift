import Foundation

/// The names and networks Veloxity never connects to. The list is Resources/Shield/wall.txt, made by Scripts/Shield/build.py.
struct Wall:Sendable {
    static let shared = Wall(text:Bundle.main.url(forResource:"wall",withExtension:"txt").flatMap { try? String(contentsOf:$0,encoding:.utf8) } ?? "")
    /// Refused as written.
    let names:Set<String>
    /// Refused with everything under them.
    let trees:Set<String>
    private let four:[ClosedRange<UInt32>]
    private let six:[ClosedRange<UInt128>]

    init(text:String) {
        var names = Set<String>(), trees = Set<String>(), four:[ClosedRange<UInt32>] = [], six:[ClosedRange<UInt128>] = []
        for row in text.split(whereSeparator:\.isNewline) {
            if row.hasPrefix("=") { names.insert(String(row.dropFirst())); continue }
            if row.hasPrefix(".") { trees.insert(String(row.dropFirst())); continue }
            let part = row.split(separator:"/")
            guard part.count == 2, let size = Int(part[1]), let base = Address(String(part[0])) else { continue }
            switch base {
            case .four(let low): four.append(low...(low | (size == 0 ? .max : ~(UInt32.max << UInt32(32 - size)))))
            case .six(let low): six.append(low...(low | (size == 0 ? .max : ~(UInt128.max << UInt128(128 - size)))))
            }
        }
        self.names = names; self.trees = trees
        self.four = four.sorted { $0.lowerBound < $1.lowerBound }
        self.six = six.sorted { $0.lowerBound < $1.lowerBound }
    }

    enum Address:Equatable, Sendable {
        case four(UInt32), six(UInt128)
        init?(_ text:String) {
            var a = in_addr(), b = in6_addr()
            if inet_pton(AF_INET,text,&a) == 1 { self = .four(UInt32(bigEndian:a.s_addr)) }
            else if inet_pton(AF_INET6,text,&b) == 1 { self = Self(sixteen:withUnsafeBytes(of:&b) { Array($0) }) }
            else { return nil }
        }
        /// An IPv4 address is often carried inside an IPv6 one. It is judged as what it is.
        init(sixteen bytes:[UInt8]) {
            let whole = bytes.reduce(UInt128(0)) { $0 << 8 | UInt128($1) }
            let head = whole >> 32
            if head == 0xffff || head == UInt128(0x0064_ff9b) << 64 { self = .four(UInt32(truncatingIfNeeded:whole)) }
            else if whole >> 112 == 0x2002 { self = .four(UInt32(truncatingIfNeeded:whole >> 80)) }
            else { self = .six(whole) }
        }
    }

    static func plain(_ host:String) -> String {
        var host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host
    }
    func refuses(_ host:String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        let name = Self.plain(host)
        if let address = Address(name) { return refuses(address) }
        if names.contains(name) { return true }
        var rest = Substring(name)
        while true {
            if trees.contains(String(rest)) { return true }
            guard let dot = rest.firstIndex(of:".") else { return false }
            rest = rest[rest.index(after:dot)...]
        }
    }
    func refuses(_ url:URL?) -> Bool { refuses(url?.host()) }
    func refuses(_ address:Address) -> Bool {
        switch address { case .four(let a): Self.finds(a,four); case .six(let a): Self.finds(a,six) }
    }
    private static func finds<T:Comparable>(_ value:T,_ list:[ClosedRange<T>]) -> Bool {
        var low = 0, high = list.count
        while low < high { let mid = (low + high) / 2; if list[mid].lowerBound <= value { low = mid + 1 } else { high = mid } }
        return low > 0 && list[low - 1].contains(value)
    }
}
