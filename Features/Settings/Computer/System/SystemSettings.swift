import SwiftUI

/// Everything about the system that is a value: its name, clock, language, network, users and look.
struct SystemSettings:View {
    let page:SystemHome.Page
    @StateObject private var store:SystemStore
    @State private var name = ""
    @State private var value = ""
    @State private var person = ""
    @State private var secret = ""
    @State private var changing:String?
    @State private var leaving:String?
    @State private var more = false
    @State private var key = ""
    @State private var port = 2222
    @State private var passwords = false
    @State private var outside = false
    init(id:UUID,page:SystemHome.Page) { self.page = page; _store = StateObject(wrappedValue:SystemStore(id)) }
    private static let after = ["system.settings"]
    private var set:DotValue { store["system.settings"] }
    var body:some View {
        SystemFrame(store:store,first:page == .look ? ["system.settings","display.about"] : page == .network ? ["system.settings","service.list"] : ["system.settings"]) {
            switch page { case .network: network; case .accounts: accounts; case .look: look; default: general }
        }
    }
    @ViewBuilder private var general:some View {
        Slab(note:systemText("The time comes from this device. Only how it is shown can be chosen.")) {
            SystemField(systemText("Name"),set["hostname"].string) { store.propose(systemText("Name"),"set.hostname",["name":.text($0)],after:Self.after) }
            PlateLine(inset:18)
            let zone = set["timezone"].string.isEmpty ? "UTC" : set["timezone"].string
            SystemField(systemText("Time zone"),zone,hint:"Asia/Taipei") { store.propose(systemText("Time zone"),"set.timezone",["zone":.text($0)],after:Self.after) }
            if zone != TimeZone.current.identifier { PlateLine(inset:18); PlateRow(title:systemText("Use the time zone of this device"),detail:TimeZone.current.identifier,action:{ store.propose(systemText("Time zone"),"set.timezone",["zone":.text(TimeZone.current.identifier)],after:Self.after) }) }
            PlateLine(inset:18)
            SystemField(systemText("Language"),set["language"].string,hint:"C.UTF-8") { store.propose(systemText("Language"),"set.language",["language":.text($0)],after:Self.after) }
        }
        let all = set["environment"].items
        Slab(note:systemText("Every program that starts from now on sees these variables. Do not keep passwords here.")) {
            ForEach(Array(all.enumerated()),id:\.offset) { _,one in
                PlateRow(title:one["name"].string,detail:one["value"].string) { Button { store.propose(one["name"].string,"set.environment",["name":one["name"]],after:Self.after) } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(L10n.string("Remove",table:.common)) }
                PlateLine(inset:18)
            }
            HStack(spacing:8) {
                CodeField(hint:systemText("Variable"),text:$name).frame(maxWidth:140)
                Text(verbatim:"=").foregroundStyle(SheetKit.soft)
                CodeField(hint:systemText("Value"),text:$value)
            }.font(.system(.body,design:.monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(18).environment(\.layoutDirection,.leftToRight)
            if !name.isEmpty { PlateLine(inset:18); PlateRow(title:L10n.string("Add",table:.common),action:{ store.propose(name,"set.environment",["name":.text(name),"value":.text(value)],after:Self.after); name = ""; value = "" }) }
        }
    }
    @ViewBuilder private var network:some View {
        let chosen = set["dns"].strings
        Slab(note:chosen.isEmpty ? systemText("Follows the network of this device: %@",set["dns_now"].strings.joined(separator:", ")) : systemText("Yours are used instead of those of the network.")) {
            SystemField(systemText("Name servers"),chosen.joined(separator:" "),hint:"1.1.1.1") { text in store.propose(systemText("Name servers"),"set.dns",["servers":.list(text.split(whereSeparator:{ " ,;".contains($0) }).map { .text(String($0)) })],after:Self.after) }
            PlateLine(inset:18)
            SystemField(systemText("Proxy"),set["proxy"].string,hint:"http://") { store.propose(systemText("Proxy"),"set.proxy",["address":.text($0)],after:Self.after) }
        }
        let on = store["service.list"].items.first { $0["name"] == "sshd" }?["running"].isOn == true
        Slab(note:systemText("With this you can sign in to this Linux from another program. It answers only this device unless you open it to the network.")) {
            PlateRow(title:systemText("Remote sign-in over SSH"),detail:on ? "dot@127.0.0.1:" + String(set["ssh_port"].string.isEmpty ? "2222" : set["ssh_port"].string) : "") { if store.busy == "ssh" { ProgressView() } else { Toggle("",isOn:Binding(get:{ on },set:{ now in store.act("ssh",now ? "service.start" : "service.stop",["name":"sshd"],after:["service.list"]) })).labelsHidden().accessibilityLabel(systemText("Remote sign-in over SSH")) } }
            PlateLine(inset:18)
            PlateRow(title:systemText("Open to the network"),detail:systemText("Others in the same network can then reach it")) { Toggle("",isOn:$outside).labelsHidden().accessibilityLabel(systemText("Open to the network")) }
            PlateLine(inset:18)
            PlateRow(title:systemText("Allow a password"),detail:systemText("A key is safer")) { Toggle("",isOn:$passwords).labelsHidden().accessibilityLabel(systemText("Allow a password")) }
            PlateLine(inset:18)
            PlateRow(title:systemText("Look at the change"),action:{ store.propose("SSH","set.ssh",["port":.number(Double(Int(set["ssh_port"].string) ?? 2222)),"password":.flag(passwords),"network":.flag(outside)],after:Self.after) })
        }
        Slab(note:systemText("The public key of the device that may sign in. It starts with ssh-.")) {
            TextField("ssh-ed25519 …",text:$key,axis:.vertical).font(.system(.footnote,design:.monospaced)).lineLimit(1...4).autocorrectionDisabled().textInputAutocapitalization(.never).padding(18)
            PlateLine(inset:18)
            PlateRow(title:systemText("Allow this key"),action:key.isEmpty ? nil : { let line = key.trimmingCharacters(in:.whitespacesAndNewlines); guard line.hasPrefix("ssh-") || line.hasPrefix("ecdsa-"), !line.contains("\n") else { store.fault = systemText("That is not a public key."); return }
                store.act("key","process.run",["command":.text("umask 077; mkdir -p ~/.ssh && printf '%s\\n' " + ShellWords.quote(line) + " >> ~/.ssh/authorized_keys")],after:[]) { _ in key = "" } }) { if store.busy == "key" { ProgressView() } }
        }
    }
    @ViewBuilder private var accounts:some View {
        Slab(note:systemText("Dots work as the user dot. Without this they can only install packages and handle services; with it they can change every file of this Linux.")) {
            PlateRow(title:systemText("dot may do everything")) { Toggle("",isOn:Binding(get:{ set["administrator"].isOn },set:{ store.propose(systemText("dot may do everything"),"set.administrator",["on":.flag($0)],after:Self.after) })).labelsHidden().accessibilityLabel(systemText("dot may do everything")) }
        }
        Slab {
            ForEach(Array(set["users"].items.enumerated()),id:\.offset) { at,one in
                let who = one["name"].string, groups = set["groups"].items.filter { $0["members"].strings.contains(who) }.map { $0["name"].string }
                if at > 0 { PlateLine(inset:18) }
                PlateRow(title:who,detail:([one["home"].string] + groups.prefix(6)).joined(separator:", ")) {
                    Menu {
                        Button(systemText("Set a password")) { secret = ""; changing = who }
                        if who != "root", who != "dot" { Button(L10n.string("Remove",table:.common),role:.destructive) { leaving = who } }
                    } label:{ Mark(name:"ellipsis",size:18).frame(width:44,height:44) }.accessibilityLabel(systemText("More"))
                }
            }
            PlateLine(inset:18)
            HStack { TextField(systemText("Name of a new user"),text:$person).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never); if !person.isEmpty { Button(L10n.string("Add",table:.common)) { store.act("user","user.add",["name":.text(person)],after:Self.after) { _ in person = "" } }.font(.face(.body)).foregroundStyle(SheetKit.tint).buttonStyle(.borderless) } }.padding(18)
        }
        .alert(systemText("Password for %@",changing ?? ""),isPresented:Binding(get:{ changing != nil },set:{ if !$0 { changing = nil } }),presenting:changing) { who in
            SecureField(systemText("Password"),text:$secret)
            Button(systemText("Apply")) { let word = secret; secret = ""; guard !word.isEmpty else { return }; store.act("password","user.password",["name":.text(who),"password":.text(word)],after:[]) }
            Button(L10n.string("Cancel",table:.common),role:.cancel) { secret = "" }
        }
        .confirmationDialog(systemText("Remove %@ and all their files?",leaving ?? ""),isPresented:Binding(get:{ leaving != nil },set:{ if !$0 { leaving = nil } }),titleVisibility:.visible,presenting:leaving) { who in
            Button(L10n.string("Remove",table:.common),role:.destructive) { store.act("user","user.remove",["name":.text(who),"home":true],after:Self.after) }
        } message:{ _ in Text(systemText("This cannot be undone.")) }
    }
    @ViewBuilder private var look:some View {
        let now = store["display.about"]
        Slab(note:systemText("Larger parts are easier to hit with a finger.")) {
            PlateRow(title:systemText("Light or dark")) { Choice(systemText("Light or dark"),selection:Binding(get:{ now["theme"].string == "light" ? "light" : "dark" },set:{ theme in store.act("look","display.theme",["theme":.text(theme),"touch":now["touch"]],after:["display.about"]) })) { Text(systemText("Dark")).tag("dark"); Text(systemText("Light")).tag("light") } }
            PlateLine(inset:18)
            PlateRow(title:systemText("Made for fingers")) { Toggle("",isOn:Binding(get:{ now["touch"].isOn },set:{ on in store.act("look","display.theme",["theme":now["theme"].string.isEmpty ? "dark" : now["theme"],"touch":.flag(on)],after:["display.about"]) })).labelsHidden().accessibilityLabel(systemText("Made for fingers")) }
        }
    }
}
