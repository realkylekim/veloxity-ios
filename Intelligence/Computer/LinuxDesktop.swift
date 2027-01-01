import Foundation

/// What Dot OS is made of, and the desktop that can be added to it. The base comes with the app. The desktop's own part
/// does too; the programs it needs come from Alpine, whose signatures `apk` checks.
enum LinuxDesktop {
    struct Release:Decodable,Sendable { var version = "", sha256 = "", size:Int64 = 0, unpacked:Int64 = 0, desktop:[String] = [] }
    static func file(_ name:String,_ kind:String) -> URL? { Bundle.main.url(forResource:name,withExtension:kind) }
    /// The archive has a name of its own, because a plain .gz would be opened by some tools on the way.
    static var image:URL? { file("dotos-core","img") }
    static let release:Release = file("dotos","json").flatMap { try? JSONDecoder().decode(Release.self,from:Data(contentsOf:$0)) } ?? Release()
    /// The window manager this version of the app works with. An older one is replaced by the one that came along.
    static let shell = "1.3.6-r0"
    /// `dot-no-3d` answers for a library of 160 MB that nothing here can use, so it goes first.
    static let parts = ["dot-no-3d","dot-desktop"]
    /// What goes with the desktop. Node.js comes with it but stays, because people use it without the desktop as well.
    static var leaves:[String] { release.desktop.filter { !["nodejs","npm"].contains($0) } }
    /// Shares that `apk` reports as "(12/345) Installing".
    static func share(_ line:String) -> Double? {
        guard let hit = line.firstMatch(of:/\(\s*(\d+)\/(\d+)\)/), let now = Double(hit.1), let all = Double(hit.2), all > 0 else { return nil }
        return now / all
    }
    static func start(display:Int,port:Int,width:Int,height:Int) -> [String] { ["/usr/bin/dot-desktop",String(display),String(port),String(width),String(height)] }
    /// Programs started from the command line find the desktop with this.
    /// The same for what cannot do without a desktop. It says that it is ready a moment before it has written down where it is.
    static let whenUp = "n=0; while [ ! -s /run/dot/desk ] && [ $n -lt 100 ]; do sleep 0.05; n=$((n+1)); done; " + join
    static let join = "[ -r /run/dot/desk ] && { set -a; . /run/dot/desk; set +a; }; "
}
