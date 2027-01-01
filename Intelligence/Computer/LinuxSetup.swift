import Foundation

/// Sets up a Linux on this device. It goes on when the person leaves the page, and says how far it is.
@MainActor final class LinuxSetup:ObservableObject {
    static let shared = LinuxSetup()
    enum Step:Sendable { case unpack, packages, finish, remove, pack }
    struct Job:Sendable { var step = Step.unpack, share = 0.0, fault:String? }
    @Published private(set) var jobs:[UUID:Job] = [:]
    private var running:[UUID:Task<Void,Never>] = [:]

    private func tell(_ id:UUID,_ step:Step,_ share:Double) { guard jobs[id] != nil else { return }; if jobs[id]!.step != step || abs(jobs[id]!.share - share) > 0.004 { jobs[id] = Job(step:step,share:min(1,max(0,share))) } }
    private func begin(_ id:UUID,_ step:Step,_ body:@escaping @MainActor () async throws -> Void) {
        guard running[id] == nil else { return }
        jobs[id] = Job(step:step)
        running[id] = Task {
            do { try await body(); jobs[id] = nil } catch {
                if Task.isCancelled || error is CancellationError { jobs[id] = nil } else { jobs[id]?.fault = ComputerText.fault(error) }
            }
            running[id] = nil
        }
    }
    /// Where it came from and what it was to become, for when the person tries again.
    private var wishes:[UUID:(file:URL?,desktop:Bool)] = [:]
    func again(_ id:UUID) {
        let step = jobs[id]?.step, wish = wishes[id]
        cancel(id)
        switch step { case .remove: undress(id); case .pack: pack(id); case .packages, .finish: desktop(id); default: repeatIt(id,desktop:wish?.desktop ?? false,from:wish?.file) }
    }
    func make(_ computer:Computer,desktop:Bool,from file:URL? = nil) {
        ComputerBook.shared.save(computer)
        repeatIt(computer.id,desktop:desktop,from:file)
    }
    /// From wherever it stopped the last time.
    func repeatIt(_ id:UUID,desktop:Bool,from file:URL? = nil) {
        wishes[id] = (file,desktop)
        begin(id,.unpack) { [self] in
            if !LinuxDisk.present(id) {
                let open = file?.startAccessingSecurityScopedResource() == true
                defer { if open { file?.stopAccessingSecurityScopedResource() } }
                try await LinuxDisk.shared.make(id,from:file) { share in Task { @MainActor in self.tell(id,.unpack,share) } }
            }
            // The first start shows whether it really works.
            guard let computer = ComputerBook.shared[id] else { return }
            let session = try await ComputerAgent.shared.connect(computer)
            // An image from somewhere else may have the desktop already.
            if try await session.link.run("command -v dot-desktop",input:nil,seconds:20,heard:{ _,_ in }).status == 0 { ComputerBook.shared.edit(id) { $0.desktop = true }; await ComputerAgent.shared.close(id) } else if desktop { try await dress(id) }
        }
    }
    func desktop(_ id:UUID) { begin(id,.packages) { [self] in try await dress(id) } }
    /// The desktop is a set of packages like any other, so it comes and goes without touching the rest.
    private func dress(_ id:UUID) async throws {
        guard let computer = ComputerBook.shared[id] else { return }
        if let free = try? ComputerBook.folder.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < 1_000_000_000 { throw ComputerFault.space }
        tell(id,.packages,0)
        let session = try await ComputerAgent.shared.connect(computer)
        guard let link = session.link as? LinuxLink, let agent = link.agent else { throw AgentProblem(L10n.string("This Linux is from an older version. Set up a new one to get the desktop.",table:.computer)) }
        for name in LinuxDesktop.parts {
            guard let file = LinuxDesktop.file(name,"apk") else { throw ComputerFault.image }
            try await link.send(file,to:"/home/dot/.dot/\(name).apk") { _ in true }
        }
        func bring(_ name:String) async throws { try await agent.call("package.import",["path":.text(".dot/\(name).apk"),"unsigned":true,"offline":true],seconds:600); try await agent.call("file.remove",["path":.text(".dot/\(name).apk")]) }
        try await bring(LinuxDesktop.parts[0])
        try await agent.call("package.add",["names":.list(LinuxDesktop.release.desktop.map { .text($0) })],seconds:3600) { line in
            if let share = LinuxDesktop.share(line) { Task { @MainActor in self.tell(id,.packages,share) } }
        }
        tell(id,.finish,0)
        try await bring(LinuxDesktop.parts[1])
        // Everything there is hit with fingers first. The person can change it in its appearance.
        _ = try? await link.run("mkdir -p /home/dot/.dot/preferences && : > /home/dot/.dot/preferences/touch",input:nil,seconds:20,heard:{ _,_ in })
        ComputerBook.shared.edit(id) { $0.desktop = true }
        // The next connection knows about the desktop.
        await ComputerAgent.shared.close(id)
    }
    func undress(_ id:UUID) {
        begin(id,.remove) {
            guard let computer = ComputerBook.shared[id] else { return }
            let session = try await ComputerAgent.shared.connect(computer)
            await session.hide()
            guard let agent = (session.link as? LinuxLink)?.agent else { return }
            let here = Set(try await agent.call("package.list").items.map { $0["name"].string })
            try await agent.call("package.remove",["names":.list((LinuxDesktop.parts + LinuxDesktop.leaves).filter(here.contains).map { .text($0) })],seconds:900)
            ComputerBook.shared.edit(id) { $0.desktop = false }
            await ComputerAgent.shared.close(id)
        }
    }
    /// Files made here wait in the temporary folder until they are handed on.
    @Published var packed:[UUID:URL] = [:]
    func pack(_ id:UUID) {
        begin(id,.pack) { [self] in
            guard let computer = ComputerBook.shared[id] else { return }
            await ComputerAgent.shared.close(id)
            let name = computer.name.components(separatedBy:CharacterSet(charactersIn:"/:\\")).joined(separator:"-")
            let file = FileManager.default.temporaryDirectory.appending(path:"\(name).tar.gz")
            try await LinuxDisk.shared.pack(id,to:file) { share in Task { @MainActor in self.tell(id,.pack,share) } }
            packed[id] = file
        }
    }
    /// `apk` warns about much that does not matter. Its errors say what went wrong.
    nonisolated static func reason(_ data:Data) -> String {
        let lines = String(decoding:data,as:UTF8.self).split(separator:"\n").map(String.init), errors = lines.filter { $0.hasPrefix("ERROR") }
        return String((errors.isEmpty ? lines.suffix(3) : errors.prefix(3)).joined(separator:"\n").prefix(400))
    }
    func cancel(_ id:UUID) { running[id]?.cancel(); running[id] = nil; jobs[id] = nil }
}

/// What the person reads.
enum ComputerText {
    /// What a computer is, for people. The words it was described with are for the models.
    static func system(_ computer:Computer) -> String {
        let words = computer.system.components(separatedBy:". ")[0]
        guard computer.kind == .linux, let mark = words.range(of:" (") else { return words }
        let kind = words[mark.upperBound...].prefix { $0 != "," && $0 != ")" }, name = words[..<mark.lowerBound].components(separatedBy:", ")[0]
        return "\u{2068}\(name)\u{2069}. " + L10n.filled(words.contains("made of Alpine") ? "Based on Alpine Linux. Runs %@ programs." : "Runs %@ programs.",table:.computer,[String(kind)])
    }
    static func fault(_ error:any Error) -> String {
        func say(_ key:String) -> String { L10n.string(key,table:.computer) }
        guard let fault = error as? ComputerFault else {
            if error is URLError { return say("There is no connection to the internet.") }
            // A tool may answer with pages. Its first lines name the trouble.
            return say("It did not work.") + " " + String(error.localizedDescription.split(separator:"\n").prefix(2).map { $0.trimmingCharacters(in:.whitespaces) }.joined(separator:" ").prefix(220))
        }
        let key = switch fault {
        case .reach: "It cannot be reached. Check the address, and that it is on and in the same network."
        case .auth: "It did not accept the user name, password or key."
        case .trust: "Its identity is not confirmed yet."
        case .timeout: "It did not answer in time."
        case .tls: "No protected connection could be agreed on."
        case .lost: "The connection broke off."
        case .refused: "It refused the connection. Check that remote access is turned on there."
        case .stopped: "It was stopped."
        case .image: "The system image is damaged. Install the app again."
        case .space: "There is not enough free space on this device."
        case .unsupported: "It asks for a way to sign in that is not supported here."
        case .other: "It did not work."
        }
        return say(key)
    }
    static func mode(_ mode:ComputerMode) -> String {
        let key = switch mode { case .disabled: "Off"; case .observe: "Only look"; case .ask: "Ask first"; case .auto: "On its own"; case .sandbox: "In a copy" }
        return L10n.string(key,table:.computer)
    }
    static func about(_ mode:ComputerMode) -> String {
        let key = switch mode {
        case .disabled: "Dots cannot use this computer."
        case .observe: "Dots can read files and see the screen, but change nothing."
        case .ask: "Dots look around freely and ask before every change."
        case .auto: "Dots work without asking. Deleting, sending and changing the system still wait for your yes."
        case .sandbox: "Dots work freely in a copy of this Linux. The original stays as it is."
        }
        return L10n.string(key,table:.computer)
    }
    static func kind(_ kind:Computer.Kind) -> String { switch kind { case .linux: "Dot OS"; case .ssh: "SSH"; case .vnc: "VNC"; case .rdp: "RDP" } }
}
