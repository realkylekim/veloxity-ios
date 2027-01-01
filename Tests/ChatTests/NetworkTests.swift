import XCTest
@testable import Veloxity

/// Bridges and proxies, without going online.
final class NetworkTests:XCTestCase {
    private let print = "2B280B23E1107BB62ABFC40DDCC8824814F80A72"
    func testBridgeLinesAreReadAndBrokenOnesNamed() {
        let text = """
        # a note
        Bridge obfs4 192.95.36.142:443 \(print) cert=abc iat-mode=0
        webtunnel [2001:db8::1]:443 \(print) url=https://example.com/x ver=0.0.1
        meek 192.0.2.20:80 url=https://example.com front=example.com
        snowflake 192.0.2.3:80 \(print) url=https://example.com
        198.51.100.7:9001 \(print)
        obfs4 192.95.36.142:443 \(print)
        obfs9 192.95.36.142:443 cert=abc
        198.51.100.7:90010
        198.51.100.7:9001" SETCONF
        """
        let read = TorSettings.read(text)
        XCTAssertEqual(read.good.map(\.transport),["obfs4","webtunnel","meek_lite","snowflake",""])
        XCTAssertEqual(read.bad.count,4)
    }
    func testEveryBuiltInBridgeCanBeRead() {
        for kind in ["obfs4","snowflake","meek"] {
            let lines = TorSettings.builtIn[kind] ?? []
            XCTAssertFalse(lines.isEmpty,kind)
            for line in lines { XCTAssertNotNil(TorSettings.Bridge(line),line) }
        }
    }
    func testOrdersForPlainBridgeBehindAProxy() {
        var set = TorSettings(); set.bridges = .custom; set.lines = "198.51.100.7:9001 \(print)"
        set.proxy.kind = .socks5; set.proxy.host = "192.168.1.2"; set.proxy.port = 1080; set.proxy.user = "a\"b"
        let orders = set.orders(doors:[:],word:"w\\d").joined(separator:"\n")
        XCTAssertTrue(orders.contains("UseBridges=1")); XCTAssertTrue(orders.contains("Socks5Proxy=\"192.168.1.2:1080\"")); XCTAssertTrue(orders.contains("a\\\"b")); XCTAssertTrue(orders.contains("w\\\\d"))
        XCTAssertFalse(orders.contains("ClientTransportPlugin="))
    }
    func testABridgeWithoutItsDoorIsLeftOut() {
        var set = TorSettings(); set.bridges = .obfs4
        XCTAssertFalse(set.orders(doors:[:],word:"").joined().contains("UseBridges=1"))
        let orders = set.orders(doors:["obfs4":"127.0.0.1:4001"],word:"").joined()
        XCTAssertTrue(orders.contains("ClientTransportPlugin=\"obfs4 socks5 127.0.0.1:4001\"")); XCTAssertTrue(orders.contains("UseBridges=1"))
    }
}
