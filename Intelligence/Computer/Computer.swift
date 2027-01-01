import Foundation

/// A computer a Dot can work on: the Linux on this device, or one that belongs to the person.
struct Computer:Codable,Identifiable,Equatable,Sendable {
    enum Kind:String,Codable,CaseIterable,Sendable { case linux, ssh, vnc, rdp }
    /// What it is preferred for.
    enum Use:String,Codable,CaseIterable,Sendable { case code, screen, heavy }

    var id = UUID()
    var kind:Kind
    var name = ""
    var host = "", port = 0
    var user = "", domain = ""
    /// Another computer over SSH that this one is reached through.
    var through:UUID?
    var gateway = "", gatewayPort = 443, gatewayUser = ""
    /// What the person says it is for. The model reads this.
    var purpose = ""
    var uses:Set<Use> = []
    var sound = false
    /// The Linux on this device also has its desktop installed.
    var desktop = false
    /// Its programs may use the text recognition, the PDF reader and the model of this device.
    var helped = false
    /// The folder both the person and this computer can see.
    var shares = false
    var added = Date()
    var used:Date?
    var mode = ComputerMode.ask
    /// Where one Dot differs.
    var dots:[String:ComputerMode] = [:]
    /// What was learned about it: tools, places of projects, what went wrong and what helped.
    var notes:[String] = []
    /// Made for one time: it is deleted when it is turned off.
    var passing = false
    /// A snapshot is taken once a day, before it starts.
    var saves = false
    /// Its system, as it described itself.
    var system = ""

    init(kind:Kind) { self.kind = kind; port = Self.port(kind) }
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        func get<T:Decodable>(_ key:CodingKeys,_ old:T) -> T { (try? box.decodeIfPresent(T.self,forKey:key)) ?? old }
        kind = try box.decode(Kind.self,forKey:.kind)
        id = try box.decode(UUID.self,forKey:.id)
        name = get(.name,name); host = get(.host,host); port = get(.port,Self.port(kind)); user = get(.user,user); domain = get(.domain,domain)
        through = try? box.decodeIfPresent(UUID.self,forKey:.through)
        gateway = get(.gateway,gateway); gatewayPort = get(.gatewayPort,gatewayPort); gatewayUser = get(.gatewayUser,gatewayUser)
        purpose = get(.purpose,purpose); uses = get(.uses,uses); sound = get(.sound,sound); shares = get(.shares,shares); desktop = get(.desktop,desktop); helped = get(.helped,helped); passing = get(.passing,passing); saves = get(.saves,saves)
        added = get(.added,added); used = try? box.decodeIfPresent(Date.self,forKey:.used)
        mode = get(.mode,mode); dots = get(.dots,dots); notes = get(.notes,notes); system = get(.system,system)
    }
    static func port(_ kind:Kind) -> Int { switch kind { case .linux: 0; case .ssh: 22; case .vnc: 5900; case .rdp: 3389 } }
    func mode(for agent:String) -> ComputerMode { dots[agent] ?? mode }
    var icon:String { switch kind { case .linux: "terminal"; case .ssh: "server.rack"; case .vnc: "display"; case .rdp: "pc" } }
}

/// How far a Dot may go on a computer.
enum ComputerMode:String,Codable,CaseIterable,Sendable { case disabled, observe, ask, auto, sandbox }

/// What a computer turned out to be able to do. Tools exist only for what is here.
enum ComputerAbility:String,CaseIterable,Sendable { case terminal, files, screen, power, snapshots, packages, processes }

struct ComputerRun:Sendable { var out = Data(), err = Data(), status:Int32 = 0; var cut = false
    var text:String { String(decoding:out,as:UTF8.self) }
}
struct ComputerFile:Sendable,Equatable { enum Kind:String,Sendable { case file, folder, link, other }; var kind:Kind, name:String, size:Int64, changed:Date, mode = "" }

/// A program that runs in a terminal and can be typed to.
protocol ComputerShell:AnyObject,Sendable {
    func type(_ data:Data) async throws
    func resize(rows:Int,columns:Int) async
    func close() async
}

/// One way of reaching a computer. A provider only does what it says it can, and the rest answers with a problem.
protocol ComputerLink:AnyObject,Sendable {
    var abilities:Set<ComputerAbility> { get }
    /// What the other side says it is, such as "Linux 6.12 aarch64".
    var system:String { get }
    func open() async throws
    func close() async
    /// Milliseconds there and back.
    func latency() async -> Double?
    func run(_ command:String,input:Data?,seconds:Double,heard:@escaping @Sendable (Int,Data)->Void) async throws -> ComputerRun
    func shell(_ command:String,rows:Int,columns:Int,heard:@escaping @Sendable (Data)->Void,ended:@escaping @Sendable (Int32)->Void) async throws -> any ComputerShell
    func list(_ path:String) async throws -> [ComputerFile]
    func look(_ path:String) async throws -> ComputerFile?
    func fetch(_ path:String,to file:URL,most:Int64,moved:@escaping @Sendable (Double)->Bool) async throws
    func send(_ file:URL,to path:String,moved:@escaping @Sendable (Double)->Bool) async throws
    /// The picture, once there is one.
    var screen:(any ComputerScreen)? { get }
    /// Starts the desktop when it is not running yet, and ends it again.
    func show() async throws -> any ComputerScreen
    func hide() async
}
extension ComputerLink {
    func latency() async -> Double? { nil }
    func run(_ command:String,input:Data?,seconds:Double,heard:@escaping @Sendable (Int,Data)->Void) async throws -> ComputerRun { throw AgentProblem("This computer has no command line here. Use its screen.") }
    func shell(_ command:String,rows:Int,columns:Int,heard:@escaping @Sendable (Data)->Void,ended:@escaping @Sendable (Int32)->Void) async throws -> any ComputerShell { throw AgentProblem("This computer has no command line here. Use its screen.") }
    func list(_ path:String) async throws -> [ComputerFile] { throw AgentProblem("Files of this computer can only be reached on its screen.") }
    func look(_ path:String) async throws -> ComputerFile? { throw AgentProblem("Files of this computer can only be reached on its screen.") }
    func fetch(_ path:String,to file:URL,most:Int64,moved:@escaping @Sendable (Double)->Bool) async throws { throw AgentProblem("Files of this computer can only be reached on its screen.") }
    func send(_ file:URL,to path:String,moved:@escaping @Sendable (Double)->Bool) async throws { throw AgentProblem("Files of this computer can only be reached on its screen.") }
    var screen:(any ComputerScreen)? { nil }
    func show() async throws -> any ComputerScreen { guard let screen else { throw AgentProblem("This computer has no screen here. Use its terminal.") }; return screen }
    func hide() async {}
}

/// Why a connection did not work, in a form the person can do something about.
enum ComputerFault:String,Error,Sendable {
    case reach, auth, trust, timeout, tls, lost, refused, stopped, image, space, unsupported, other
    /// `key:` texts come from the native cores.
    static func read(_ text:String) -> Self {
        let head = text.split(separator:":").first.map(String.init) ?? text
        switch head {
        case "reach": return .reach
        case "auth": return .auth
        case "trust": return .trust
        case "timeout": return .timeout
        case "lost": return .lost
        case "refused": return .refused
        case "kind": return .unsupported
        case "key": return .auth
        default: return .other
        }
    }
}

extension ComputerFault:LocalizedError {
    /// For the model. The person reads `ComputerText.fault`.
    var errorDescription:String? {
        switch self {
        case .reach: "The computer cannot be reached. It may be off, asleep or in another network."
        case .auth: "It did not accept the name, password or key. Only the person can correct that in Settings, Intelligence, Computer."
        case .trust: "Its identity is not confirmed. The person has to connect to it once in Settings, Intelligence, Computer."
        case .timeout: "It did not answer in time."
        case .tls: "No protected connection could be agreed on."
        case .lost: "The connection broke off. Try again."
        case .refused: "It refused the connection."
        case .stopped: "It was stopped."
        case .image: "The system image is missing or damaged."
        case .space: "There is not enough free space on this device."
        case .unsupported: "It asks for something that is not supported here."
        case .other: "The connection failed."
        }
    }
}

/// The settings that hold for every computer.
struct ComputerSettings:Codable,Equatable,Sendable {
    var on = true
    /// The computer a Dot starts with.
    var first:[String:UUID] = [:]
    var steps = 60
    /// Seconds one command may take before it is stopped.
    var seconds = 120
    /// Stops the Linux on this device when nobody used it for so many minutes.
    var rest = 10
    /// Services that may read what a computer shows, once the person said so for good.
    var readers:Set<String> = []
    /// Most space one computer on this device may take, in GB.
    var space = 8
    init() {}
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        func get<T:Decodable>(_ key:CodingKeys,_ old:T) -> T { (try? box.decodeIfPresent(T.self,forKey:key)) ?? old }
        on = get(.on,on); first = get(.first,first); steps = get(.steps,steps); seconds = get(.seconds,seconds); rest = get(.rest,rest); space = get(.space,space); readers = get(.readers,readers)
    }
    static let key = "computer.settings"
    static func load(_ store:UserDefaults = .standard) -> Self { store.data(forKey:key).flatMap { try? JSONDecoder().decode(Self.self,from:$0) } ?? Self() }
    static func edit(_ change:(inout Self)->Void) { var now = load(); change(&now); UserDefaults.standard.set(try? JSONEncoder().encode(now),forKey:key) }
}
