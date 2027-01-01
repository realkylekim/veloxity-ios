import Foundation

/// What a node that shares its internet says about it, so that others can choose. It is measured, not promised.
struct MeshExitSign:Codable,Sendable,Equatable {
    enum Way:UInt8,Codable,Sendable { case wifi, mobile, wired, other }
    var way:Way
    /// Takes only people its owner knows.
    var known = false
    /// Places that are still free.
    var free:Int
    /// Steps of ten milliseconds and of 128 kB per second, so that the network is not told every small change.
    var delay:Int, speed:Int
    var six:Bool
    /// Tenths. Ten while it is charging.
    var battery:Int
    var warm = false
    var words:Data { Data("exit \(way.rawValue) \(known) \(free) \(delay) \(speed) \(six) \(battery) \(warm)".utf8) }
}
