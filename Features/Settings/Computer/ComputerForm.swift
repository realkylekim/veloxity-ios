import SwiftUI
import UIKit

private func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }

/// Address and sign-in of a computer. It is tried before it is saved, one step after the other, so it is clear what is missing.
struct ComputerForm:View {
    private enum Stage:Equatable { case none, reach, sign, done(String), doubt(ComputerDoubt), failed(String) }
    @State private var computer:Computer
    @State private var secret:ComputerSecret
    @State private var port:String
    @State private var stage = Stage.none
    @State private var byKey:Bool
    @State private var line = ""
    @State private var copied = false
    @State private var trial:Task<Void,Never>?
    private let old:Bool, close:(UUID?)->Void
    init(_ computer:Computer,close:@escaping (UUID?)->Void) {
        let secret = ComputerVault.load(computer.id)
        _computer = State(initialValue:computer); _secret = State(initialValue:secret); _port = State(initialValue:String(computer.port)); _byKey = State(initialValue:!secret.key.isEmpty)
        old = ComputerBook.shared[computer.id] != nil
        self.close = close
    }
    private var ready:Bool { !computer.host.trimmingCharacters(in:.whitespaces).isEmpty && Int(port).map { (1...65535).contains($0) } ?? false && (computer.kind != .ssh || !computer.user.isEmpty) }
    private var busy:Bool { stage == .reach || stage == .sign }

    var body:some View {
        SheetPage(title:title,done:say("Check and save"),ready:ready && !busy,commit:check,close:{ trial?.cancel(); if !old { ComputerTrust.forget(computer.id) }; close(nil) }) {
            status
            Plate(note:hint) {
                field(say("Name"),$computer.name,hint:computer.host.isEmpty ? say("My computer") : computer.host,plain:true)
                PlateLine(); field(say("Address"),$computer.host,hint:"192.168.1.20",kind:.URL)
                PlateLine(); field(say("Port"),$port,hint:String(Computer.port(computer.kind)),kind:.numberPad)
            }
            Plate(title:say("Sign in"),note:say("Kept in the keychain of this device. No model ever sees it.")) {
                field(computer.kind == .vnc ? say("User name, if it asks for one") : say("User name"),$computer.user,hint:"")
                if computer.kind == .rdp { PlateLine(); field(say("Domain, if there is one"),$computer.domain,hint:"") }
                if computer.kind == .ssh { PlateLine(); PlateRow(title:say("Use a key")) { Toggle("",isOn:$byKey).labelsHidden() } }
                PlateLine()
                if byKey, computer.kind == .ssh { keys } else { hidden(say("Password"),$secret.password) }
            }
            if computer.kind == .vnc, !tunnels.isEmpty {
                Plate(note:say("Many VNC servers send the picture unencrypted. Through SSH nobody can read along.")) {
                    PlateRow(title:say("Go through SSH")) {
                        Choice(say("Go through SSH"),selection:$computer.through) {
                            Text(say("Directly")).tag(UUID?.none)
                            ForEach(tunnels) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                    }
                }
            }
            if computer.kind == .rdp {
                Plate(title:say("Remote Desktop Gateway"),note:say("Only if your company uses one.")) {
                    field(say("Address"),$computer.gateway,hint:"")
                    if !computer.gateway.isEmpty { PlateLine(); field(say("User name"),$computer.gatewayUser,hint:computer.user); PlateLine(); hidden(say("Password"),$secret.gateway) }
                }
                Plate(note:say("Windows sees one folder of this app, called Computer in Files. Nothing else is shared.")) {
                    PlateRow(title:say("Play its sound here")) { Toggle("",isOn:$computer.sound).labelsHidden() }
                    PlateLine()
                    PlateRow(title:say("Share a folder")) { Toggle("",isOn:$computer.shares).labelsHidden() }
                }
            }
        }
        .onDisappear { trial?.cancel() }
    }
    private var title:String { switch computer.kind { case .rdp: say("Windows PC"); case .vnc: say("Mac or Linux desktop"); default: say("Linux, Mac or server") } }
    private var tunnels:[Computer] { ComputerBook.shared.all.filter { $0.kind == .ssh } }
    private var hint:String {
        switch computer.kind {
        case .ssh: say("On a Mac, turn on Remote Login in System Settings, General, Sharing.")
        case .vnc: say("On a Mac, turn on Screen Sharing in System Settings, General, Sharing.")
        default: say("On the PC, turn on Remote Desktop in Settings, System. Windows Home does not have it.")
        }
    }
    private func field(_ title:String,_ text:Binding<String>,hint:String,kind:UIKeyboardType = .default,plain:Bool = false) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title).font(.face(.footnote)).foregroundStyle(SheetKit.soft).accessibilityHidden(true)
            TextField(hint,text:text).font(.face(.body)).keyboardType(kind).textInputAutocapitalization(plain ? .sentences : .never).autocorrectionDisabled().accessibilityLabel(title)
        }.padding(.horizontal,16).padding(.vertical,10)
    }
    private func hidden(_ title:String,_ text:Binding<String>) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title).font(.face(.footnote)).foregroundStyle(SheetKit.soft).accessibilityHidden(true)
            SecureField("",text:text).font(.face(.body)).textContentType(.password).accessibilityLabel(title)
        }.padding(.horizontal,16).padding(.vertical,10)
    }

    // MARK: Keys

    @ViewBuilder private var keys:some View {
        if secret.key.isEmpty {
            PlateRow(icon:"key",title:say("Make a new key"),action:make)
            PlateLine(inset:54)
            PlateRow(icon:"doc.on.clipboard",title:say("Paste a private key"),action:{ if let text = UIPasteboard.general.string, text.contains("PRIVATE KEY") { secret.key = text; show() } else { stage = .failed(say("There is no private key on the clipboard.")) } })
        } else {
            hidden(say("Passphrase of the key, if it has one"),$secret.passphrase).onChange(of:secret.passphrase) { show() }
            if !line.isEmpty {
                PlateLine()
                PlateRow(icon:copied ? "check" : "doc.on.doc",title:copied ? say("Copied") : say("Copy the public key"),detail:say("Add this line to ~/.ssh/authorized_keys on the computer."),action:{ UIPasteboard.general.string = line; copied = true })
            }
            PlateLine()
            PlateRow(icon:"trash",title:say("Remove the key"),destructive:true,action:{ secret.key = ""; secret.passphrase = ""; line = "" })
        }
        EmptyView().onAppear(perform:show)
    }
    private func make() {
        var open:UnsafeMutablePointer<CChar>?
        guard let made = VXShellMakeKey("veloxity",&open) else { return }
        secret.key = ShellLink.taken(made); line = ShellLink.taken(open); secret.passphrase = ""; copied = false
    }
    private func show() { line = secret.key.isEmpty ? "" : ShellLink.taken(VXShellReadKey(secret.key,secret.passphrase)) }

    // MARK: Trying it

    @ViewBuilder private var status:some View {
        switch stage {
        case .none: EmptyView()
        case .reach,.sign: Plate { HStack(spacing:14) { ProgressView(); Text(stage == .reach ? say("Looking for the computer") : say("Signing in")).font(.face(.body)); Spacer(); Button(say("Cancel")) { trial?.cancel(); stage = .none }.font(.face(.body)).buttonStyle(.borderless) }.padding(16).frame(minHeight:54) }
        case .done(let text): Plate { PlateRow(icon:"check",tint:SheetKit.tint,title:say("Connected"),detail:text) }
        case .failed(let text): Plate { PlateRow(icon:"exclamationmark.triangle",title:text); PlateLine(inset:54); PlateRow(title:say("Save it anyway"),action:save) }
        case .doubt(let doubt):
            Plate(title:doubt.changed ? say("This is not the same computer as before") : say("Is this your computer?"),
                  note:doubt.changed ? say("Its key has changed. That happens after a new installation, but also when somebody stands in between. Only go on when you know why.") : say("Compare this fingerprint with the one on the computer. It is only asked for once.")) {
                VStack(alignment:.leading,spacing:6) { Text(doubt.print).font(.system(.footnote,design:.monospaced)).textSelection(.enabled); if !doubt.name.isEmpty { Text(doubt.name).font(.face(.footnote)).foregroundStyle(SheetKit.soft) } }.padding(16)
                PlateLine()
                PlateRow(title:doubt.changed ? say("Trust the new key") : say("Trust"),destructive:doubt.changed,action:{ ComputerTrust.keep(doubt.owner,doubt.place,doubt.print); check() })
            }
        }
    }
    private var whole:(Computer,ComputerSecret) {
        var made = computer, kept = secret
        made.host = made.host.trimmingCharacters(in:.whitespaces); made.gateway = made.gateway.trimmingCharacters(in:.whitespaces); made.port = Int(port) ?? Computer.port(made.kind)
        if made.name.trimmingCharacters(in:.whitespaces).isEmpty { made.name = old ? made.host : ComputerBook.shared.fresh(made.host) }
        if byKey, made.kind == .ssh { kept.password = "" } else { kept.key = ""; kept.passphrase = "" }
        if made.gateway.isEmpty { kept.gateway = "" }
        if !old, made.uses.isEmpty { made.uses = made.kind == .ssh ? [.code,.heavy] : [.screen] }
        return (made,kept)
    }
    private func check() {
        trial?.cancel()
        let (made,kept) = whole, way = made.through.flatMap { ComputerBook.shared[$0] }
        stage = .reach
        trial = Task {
            if way == nil, await ComputerPing.time(made.gateway.isEmpty ? made.host : made.gateway,made.gateway.isEmpty ? made.port : made.gatewayPort) == nil { if !Task.isCancelled { stage = .failed(ComputerText.fault(ComputerFault.reach)) }; return }
            guard !Task.isCancelled else { return }
            stage = .sign
            do {
                await ComputerAgent.shared.close(made.id)
                let link = try await ComputerConnector.open(made,secret:kept,through:way), time = await link.latency()
                let bare = (link as? ViewLink).map { $0.guarded < 2 && way == nil } ?? false
                let system = link.system
                await link.close()
                guard !Task.isCancelled else { return }
                computer.system = system
                stage = .done([system,time.map { say("%lld ms away",Int($0.rounded())) } ?? "",bare ? say("The picture is not encrypted. Only use it in a network you trust.") : ""].filter { !$0.isEmpty }.joined(separator:"\n"))
                TouchFeedback.shared.play(.success)
                try? await Task.sleep(for:.seconds(bare ? 3 : 1.2))
                if !Task.isCancelled { save() }
            } catch let doubt as ComputerDoubt { stage = .doubt(doubt) }
            catch { if !Task.isCancelled { stage = .failed(ComputerText.fault(error)); TouchFeedback.shared.play(.warning) } }
        }
    }
    private func save() {
        let (made,kept) = whole
        guard ComputerVault.save(kept,for:made.id) else { stage = .failed(say("The keychain did not take the password. Unlock the device and try again.")); return }
        ComputerBook.shared.save(made)
        close(made.id)
    }
}
