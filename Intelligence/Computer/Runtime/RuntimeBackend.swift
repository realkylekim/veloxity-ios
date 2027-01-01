import Foundation

/// How the programs of a computer are carried out. The words matter: a processor that runs them itself, one that is shared by
/// hardware, and a program that reads every instruction are different things with very different speeds.
struct RuntimeBackend:Equatable,Sendable,Identifiable {
    enum Kind:String,CaseIterable,Sendable {
        /// The processor of another computer runs them directly.
        case remote
        /// A program of this app reads the instructions, which it has taken apart once, and carries them out. The Linux system
        /// calls are answered by the app itself, so there is no second kernel.
        case interpreted
        /// The processor runs a second system by itself.
        case virtualized
        /// Instructions are rewritten for this processor while the program runs.
        case translated
        /// A whole computer with all its parts is imitated.
        case emulated
    }
    /// Why a way is closed. These are limits of the system and not of the app.
    enum Barrier:String,Sendable { case hypervisor, code, slower }
    let kind:Kind
    /// What programs have to be made for.
    let machines:[String]
    let barrier:Barrier?
    var id:Kind { kind }
    var open:Bool { barrier == nil }

    /// Every way there is, and whether this device lets an app take it.
    static let all:[Self] = [
        .init(kind:.interpreted,machines:["i686"],barrier:nil),
        .init(kind:.remote,machines:[],barrier:nil),
        // Hypervisor.framework and Virtualization.framework exist on the Mac only.
        .init(kind:.virtualized,machines:["aarch64"],barrier:.hypervisor),
        // Writing instructions and then running them takes a right that iOS gives to browsers and debuggers.
        .init(kind:.translated,machines:["x86_64","aarch64"],barrier:.code),
        // Possible without any right, but a second kernel would be interpreted as well, for no program that needs it.
        .init(kind:.emulated,machines:["x86_64","aarch64"],barrier:.slower)
    ]
    static func of(_ computer:Computer) -> Self { all.first { $0.kind == (computer.kind == .linux ? .interpreted : .remote) }! }

    /// The kind of program a file is, from its first bytes. Nil for anything that is no Linux program.
    static func machine(_ head:Data) -> String? {
        let b = [UInt8](head.prefix(20))
        guard b.count == 20, b[0] == 0x7F, b[1] == 0x45, b[2] == 0x4C, b[3] == 0x46 else { return nil }
        let code = b[5] == 2 ? Int(b[18]) << 8 | Int(b[19]) : Int(b[19]) << 8 | Int(b[18])
        return [3:"i686",40:"arm",62:"x86_64",183:"aarch64",243:"riscv"][code] ?? "other"
    }
}
