import Combine
import XCTest
@testable import Veloxity

private func raw(_ id:String,_ name:String = "",_ kind:String = "item",_ parent:String? = nil,
                 _ at:Int = 0,_ values:[String:DotValue] = [:]) -> DotValue {
    var fields = values
    fields["id"] = .text(id); fields["name"] = .text(name); fields["kind"] = .text(kind)
    fields["at"] = .number(Double(at)); fields["in"] = parent.map(DotValue.text)
    return .object(fields)
}
private func item(_ name:String,_ kind:String = "item",_ values:[String:DotValue] = [:]) -> PartNode {
    PartNode(raw(name,name,kind,nil,0,values))!
}
private func treeOf(_ nodes:[DotValue]) -> PartTree {
    var tree = PartTree()
    XCTAssertTrue(tree.apply(["nodes":.list(nodes)]).accepted)
    XCTAssertTrue(tree.waiting.isEmpty)
    return tree
}
private func menu(_ groups:[[PartNode]],_ place:MenuSetting.Place = .context(onItem:false),
                  _ role:ProgramKnowledge.Role? = .files,chosen:Int = 0,extra:[PartNode] = []) -> MenuPlan {
    let all = groups.flatMap { $0 } + extra
    return MenuSense.plan(groups,.init(place:place,role:role,chosen:chosen),
                          find:{ id in all.first { $0.id == id } },kids:{ _ in false },extra:extra)
}

final class NativeSenseTests:XCTestCase {
    /// Mousepad indents with ctrl+I and ctrl+U, which are italic and underline elsewhere.
    func testANameSaysMoreThanItsKeys() {
        XCTAssertEqual(CommandSense.read(item("Increase Indent","item",["keys":"Ctrl+I"])),.indent)
        XCTAssertEqual(CommandSense.read(item("Decrease Indent","item",["keys":"Ctrl+U"])),.outdent)
        XCTAssertNil(CommandSense.read(item("Insert Tab Stop","item",["keys":"Ctrl+I"])))
        XCTAssertEqual(CommandSense.read(item("Italic","item",["keys":"Ctrl+I"])),.italic)
        XCTAssertEqual(CommandSense.read(PartNode(raw("1.1","","button",nil,0,["keys":"Ctrl+I"]))!),.italic)
        XCTAssertEqual(menu([[item("Cut","item",["off":true]),item("Undo")]],.bar,.editor).hint,"Select something first to cut or copy it.")
    }
    func testPriorityAndCacheByKind() {
        XCTAssertEqual(CommandSense.read(item("Open","item",["icon":"document-save-as-template-symbolic","keys":"Ctrl+N"])),.saveAs)
        XCTAssertEqual(CommandSense.read(item("Cut","button",["icon":"gtk-undo-symbolic"])),.undo)
        XCTAssertEqual(CommandSense.read(item("Unknown","button",["icon":"unknown","keys":"<Primary><Shift>s"])),.saveAs)
        XCTAssertEqual(CommandSense.read(item("Open","button",["icon":"unknown","keys":"<Primary><Shift>s"])),.open)
        XCTAssertEqual(CommandSense.read(item("Open","search",["icon":"unknown","keys":"<Primary><Shift>s"])),.find)
        XCTAssertNil(CommandSense.read(item("Open","label",["icon":"unknown","keys":"<Primary><Shift>s"])))
        XCTAssertEqual(CommandSense.read(item("Unknown","check",["keys":"Ctrl+H"])),.showHidden)
        XCTAssertEqual(CommandSense.read(item("Unknown","item",["keys":"Ctrl+H","v":false])),.showHidden)
        XCTAssertNil(CommandSense.read(item("Unknown","item",["keys":"Ctrl+H"])))
        XCTAssertEqual(CommandSense.read(item("Unknown","item",["keys":"Alt+Left"])),.back)
        XCTAssertEqual(CommandSense.read(item("Unknown","item",["keys":"Alt+Return"])),.properties)
        XCTAssertEqual(CommandSense.read(item("Unknown","item",["keys":"Ctrl++"])),.zoomIn)
        XCTAssertEqual(CommandSense.glyph(item("Unknown","spin")),"chevron.up.chevron.down")
        XCTAssertEqual(CommandSense.glyph(item("Unknown")),"command.any")
        XCTAssertEqual(CommandSense.glyph(item("Save")),PartCommand.save.glyph)
        XCTAssertNil(CommandSense.read(item("Copy my project.txt")))
        XCTAssertNil(CommandSense.read(item("Paste Special")))
    }
    func testGuestLanguagesAndMnemonics() {
        for name in ["_Save As...","另存新檔(_A)…","另存为(&A)...","名前を付けて保存","다른 이름으로 저장",
                     "Enregistrer sous…","Speichern &unter...","Guardar como","Salva con nome","Salvar como","Opslaan als"] {
            XCTAssertEqual(CommandSense.read(item(name)),.saveAs,name)
        }
        for name in ["&Copy","複製","复制","コピー","복사","Copier","Kopieren","Copiar","Copia","Kopiëren"] {
            XCTAssertEqual(CommandSense.read(item(name)),.copy,name)
        }
        XCTAssertEqual(CommandSense.title(" _Save && E&xit... "),"Save & Exit")
        XCTAssertEqual(CommandSense.title("A__B & C"),"A_B & C")
        XCTAssertEqual(CommandSense.title("gtk-new"),"New"); XCTAssertEqual(CommandSense.title("gtk-select-all"),"Select all"); XCTAssertEqual(CommandSense.title("gtk-ok"),"OK")
        XCTAssertEqual(CommandSense.title("gtk-3.0 Settings"),"gtk-3.0 Settings")
        XCTAssertEqual(CommandSense.title("開啟…(&O)"),"開啟")
        XCTAssertEqual(CommandSense.title("完全に削除（_D）"),"完全に削除")
        XCTAssertEqual(CommandSense.read(item("Undo Typing")),.undo)
        XCTAssertEqual(CommandSense.read(item("Edit","item",["icon":"view-list-compact-symbolic"])),.viewCompact)
    }
    func testKeyDisplay() {
        for (input,expected) in ["Ctrl+Shift+s":"⇧⌘S","Ctrl+Shift+Alt+Super+Return":"⌃⌥⇧⌘↩","Alt+Right":"⌥→",
                                 "Control+Page_Up":"⌘⇞","Page Down":"⇟","Delete":"⌦","BackSpace":"⌫","Escape":"⎋",
                                 "Shift+Tab":"⇧⇥","Left":"←","Up":"↑","Down":"↓","Ctrl++":"⌘+","F12":"F12","":""] {
            XCTAssertEqual(MenuSense.keys(input),expected,input)
        }
    }
    func testBackgroundKeepsIDsAndOneHint() {
        let groups = [[item("Properties"),item("Other"),item("Copy","item",["off":true])],[],
                      [item("Select All"),item("Rename","item",["off":true]),item("Paste","item",["off":true])],
                      [item("Refresh"),item("New File"),item("New Folder")]]
        let extra = [item("Icons"),item("Reload"),item("Show Hidden Files"),item("Sort By"),item("Open"),item("Share")]
        let result = menu(groups,extra:extra)
        let rows = result.groups.flatMap { $0 }
        XCTAssertEqual(rows.map(\.id),["New Folder","New File","Paste","Sort By","Icons","Show Hidden Files","Refresh","Select All","Other","Properties"])
        XCTAssertTrue(result.quick.isEmpty); XCTAssertTrue(result.groups.allSatisfy { $0.count >= 2 })
        XCTAssertEqual(rows[2].reason,"The clipboard is empty.")
        XCTAssertEqual(result.hint,"Choose something first to cut, copy, rename or delete it.")
        XCTAssertEqual(Set(rows.map(\.id)).subtracting((groups.flatMap { $0 } + extra).map(\.id)),[])
    }
    func testFileQuickRowAndDanger() {
        let nodes = ["Delete","Properties","Open With","Rename","Cut","Copy","Share","Paste","Move to Trash",
                     "Open","Copy Path","Make Link","Compress","Delete Permanently"].map { item($0) }
        let plan = menu([nodes],.context(onItem:true),chosen:1)
        XCTAssertEqual(plan.quick.map(\.id),["Cut","Copy","Paste","Rename","Move to Trash"])
        XCTAssertEqual(plan.groups.flatMap { $0 }.map(\.id),["Open","Open With","Share","Copy Path","Make Link","Compress","Properties","Delete","Delete Permanently"])
        XCTAssertTrue(plan.groups.last?.allSatisfy(\.danger) == true)
        XCTAssertTrue(plan.quick.last?.danger == true)
        XCTAssertEqual(Set((plan.quick + plan.groups.flatMap { $0 }).map(\.id)),Set(nodes.map(\.id)))
        let few = menu([[item("Paste"),item("Copy"),item("Cut","item",["off":true])]],.context(onItem:true))
        XCTAssertTrue(few.quick.isEmpty); XCTAssertEqual(few.groups.flatMap { $0 }.count,2)
    }
    func testTextQuickRowAndBarOrder() {
        let nodes = [item("Paste"),item("Redo"),item("Cut"),item("Copy"),item("Undo"),item("_Copy"),item("Other")]
        let text = menu([nodes],.popup,.editor)
        XCTAssertEqual(text.quick.map(\.id),["Undo","Redo","Cut","Copy","Paste"])
        XCTAssertEqual(text.groups.flatMap { $0 }.map(\.id),["Other"])
        let bar = menu([nodes],.bar,.editor,extra:[item("Sort")])
        XCTAssertEqual(bar.groups.flatMap { $0 }.map(\.id),["Paste","Redo","Cut","Copy","Undo","Other"])
        XCTAssertTrue(bar.quick.isEmpty)
        let duplicate = menu([[item("Copy","item",["off":true]),item("Copier")]],.bar)
        XCTAssertNil(duplicate.hint); XCTAssertEqual(duplicate.groups.first?.first?.id,"Copier")
    }
    func testDisabledAndFallback() {
        let nodes = ["Undo","Redo","Save","Paste","Back","Forward","Restore","Unknown","Cut","Rename"].map { item($0,"item",["off":true]) }
        let plan = menu([nodes],.bar)
        let rows = plan.groups.flatMap { $0 }
        XCTAssertEqual(rows.map(\.id),["Undo","Redo","Save","Paste","Back","Forward","Restore"])
        XCTAssertTrue(rows.allSatisfy { $0.off && $0.reason != nil })
        XCTAssertEqual(rows.first?.reason,"There is nothing to undo.")
        XCTAssertEqual(rows[2].reason,"Everything is saved.")
        let fallback = menu([Array(nodes.suffix(3))],.bar)
        XCTAssertEqual(fallback.groups.flatMap { $0 }.map(\.id),["Unknown","Cut","Rename"])
        XCTAssertNil(fallback.hint)
        XCTAssertTrue(menu([[],[item("Ignore","item",["hidden":true]),item("-","separator")]]).isEmpty)
    }
    func testMarksFromGTKAndRoles() {
        let nodes = [item("A","item",["group":"g","v":true]),item("B","radio",["v":false]),item("C","item",["v":false]),
                     item("D","check",["v":true]),item("E","item",["submenu":true]),item("F")]
        let result = MenuSense.plan([nodes],.init(place:.submenu,role:nil,chosen:0),find:{ _ in nil },kids:{ $0 == "F" })
        XCTAssertEqual(result.groups.flatMap { $0 }.map(\.mark),[.chosen,.none,.off,.on,.open,.open])
    }
    func testTitles() {
        for (raw,key) in ["menu://applications/":"Applications","trash:///":"Trash","network:///":"Network",
                          "recent:///":"Recent","computer:///":"Computer","search://query":"Search"] {
            XCTAssertEqual(WindowName.read(raw + " – Files",program:"thunar",name:"Files").title,key)
        }
        let note = WindowName.read("*~/Notes/readme.txt - Mousepad",program:"mousepad",name:"Mousepad")
        XCTAssertEqual(note.title,"readme.txt"); XCTAssertEqual(note.place,"~/Notes"); XCTAssertTrue(note.edited)
        let file = WindowName.read("Files: file:///home/My%20Notes/Caf%C3%A9.txt",program:"thunar",name:"Files")
        XCTAssertEqual(file.title,"Café.txt"); XCTAssertEqual(file.place,"/home/My Notes")
        let windows = WindowName.read(#"Notepad — *C:\Work\new.txt"#,program:"notepad.exe",name:"Notepad")
        XCTAssertEqual(windows.title,"new.txt"); XCTAssertEqual(windows.place,#"C:\Work"#); XCTAssertTrue(windows.edited)
        XCTAssertEqual(WindowName.read("Untitled - Notepad",program:"notepad.exe",name:"Notepad").title,"Untitled")
        XCTAssertEqual(WindowName.read("Report - Someone",program:"mousepad",name:"Mousepad").title,"Report - Someone")
        XCTAssertEqual(WindowName.read(" * ",program:"app",name:"Writer").title,"Writer")
        XCTAssertFalse(WindowName.read("",program:"",name:"").title.isEmpty)
    }
    func testKnownPrograms() {
        let examples:[ProgramKnowledge.Role:[String]] = [
            .files:[#"C:\Windows\Explorer.EXE"#,"thunar"],.editor:["notepad.exe","Mousepad"],.terminal:["xterm"],.monitor:["taskmgr.exe"],
            .browser:["chromium","helium","firefox"],.settings:["xfce4-settings-manager","gnome-control-center"],
            .ide:["code","Code.exe"],.media:["vlc","mpv"],.office:["libreoffice-writer.desktop","soffice","winword.exe","excel.exe"],
            .calculator:["galculator","gnome-calculator","calc.exe"],.archive:["xarchiver","engrampa","file-roller","7zfm.exe"],
            .wizard:["msiexec.exe","setup.exe","Example-Setup.exe"]
        ]
        for (role,names) in examples {
            for name in names { XCTAssertEqual(ProgramKnowledge.role(name),role,name) }
        }
        XCTAssertNil(ProgramKnowledge.role("My notes - Mousepad"))
    }
    func testStructureAndKnownPrecedence() {
        let grid = [raw("pad","","grid")] + "0123456789+=".enumerated().map { raw("k\($0.offset)",String($0.element),"button","pad",$0.offset) }
        XCTAssertEqual(ProgramProfile.detect(treeOf(grid),program:"").style,.keypad)
        XCTAssertEqual(ProgramProfile.detect(treeOf(grid),program:"code").style,.workbench)
        XCTAssertNil(ProgramProfile.detect(treeOf(Array(grid.dropLast())),program:"").role)
        let wizard = [raw("page","","page"),raw("actions","","box",nil,1,["side":"row"]),raw("a","< &Back","button","actions"),
                      raw("b","_Next >","button","actions",1),raw("c","Cancel","button","actions",2)]
        XCTAssertEqual(ProgramProfile.detect(treeOf(wizard),program:"").role,.wizard)
        XCTAssertNil(ProgramProfile.detect(treeOf(wizard + [raw("p2","","page")]),program:"").role)
        let form = [raw("tabs","","tabs"),raw("options","Options","page","tabs")] + (0..<5).map { raw("e\($0)","Field \($0)","entry","options",$0) }
        XCTAssertEqual(ProgramProfile.detect(treeOf(form),program:"").style,.form)
        let editor = [raw("doc","","text",nil,0,["rect":[0,0,500,400]])]
        XCTAssertEqual(ProgramProfile.detect(treeOf(editor),program:"").role,.editor)
        XCTAssertNil(ProgramProfile.detect(treeOf(editor + [raw("doc2","","text")]),program:"").role)
        XCTAssertNil(ProgramProfile.detect(treeOf([raw("doc","","text",nil,0,["rect":[0,0,500,400],"edit":false])]),program:"").role)
    }
}

extension NativeSenseTests {
    func testMenuOnlyEditorAndTaste() {
        let names = ["Find","Undo","Save","Redo","Help","Special"]
        let bar = [raw("bar","","menubar"),raw("file","File","item","bar",0,["submenu":true]),raw("menu","","menu","file")]
        let entries = names.enumerated().map { raw("m\($0.offset)",$0.element,"item","menu",$0.offset) }
        var tree = treeOf(bar + entries)
        func plan(_ taste:ControlTaste = .init()) -> NativePlan {
            AdaptiveLayoutEngine.plan(tree,size:CGSize(width:390,height:700),sizeClass:.compact,program:"notepad.exe",taste:taste)
        }
        XCTAssertEqual(plan().toolbar,["m2","m1","m3","m0"])
        XCTAssertTrue(plan().overflow.isEmpty)
        tree.apply(["nodes":[raw("m1","Undo","item","menu",1,["off":true])]])
        XCTAssertEqual(plan().toolbar,["m2","m1","m3","m0"])
        var taste = ControlTaste()
        taste.hidden = ["redo"]; taste.added = ["help","File/Special","missing"]; taste.tools = ["find","save","help"]
        XCTAssertEqual(plan(taste).toolbar,["m0","m2","m4","m5","m1"])
        tree.apply(["nodes":[raw("tools","","toolbar"),raw("save","Save","button","tools"),raw("s","","separator","tools",1),
                            raw("other","Save","button","tools",2),raw("s2","","separator","tools",3)]])
        XCTAssertEqual(plan().toolbar,["save","m1","m3","m0"])
        XCTAssertTrue(plan().overflow.isEmpty)
        XCTAssertTrue(plan().menus.flatMap(\.commands).contains { $0.id == "m2" })
        XCTAssertEqual(plan().profile.style,.editor)
        taste.density = .expanded
        XCTAssertEqual(plan(taste).density,.expanded)
    }
    func testStableKeysAndRedundantLabels() throws {
        let parts = [raw("win","Unsaved.txt","window"),raw("bar","","menubar","win"),raw("edit","_Edit","item","bar"),raw("menu","","menu","edit"),
                     raw("paste","Paste Special…","item","menu",0,["icon":"edit-paste"]),raw("paste2","Paste","item","menu",1),
                     raw("copy","C&opy","item","menu",2),raw("tabs","","tabs","win",1),raw("p","Display","page","tabs"),
                     raw("r1","Display","label","p"),raw("r2","Font:","label","p",1),raw("f","Font","font","p",2),
                     raw("title","Effects","label","p",3,["bold":true]),raw("r3","Effects","label","p",4),
                     raw("h","Visible","label","p",5),raw("toggle","","switch","p",6)]
        let tree = treeOf(parts)
        let keys = TasteStore.keys(tree.visible,tree)
        XCTAssertEqual(keys["paste"],"Edit/Paste Special")
        XCTAssertEqual(keys["paste2"],"Edit/Paste")
        XCTAssertEqual(keys["copy"],"copy")
        for node in tree.visible { XCTAssertEqual(TasteStore.key(node,tree),keys[node.id]) }
        let layout = AdaptiveLayoutEngine.plan(tree,size:CGSize(width:800,height:600),sizeClass:.regular)
        XCTAssertTrue(Set(["r1","r2","r3"]).isDisjoint(with:layout.content))
        let rows = layout.forms.flatMap(\.rows)
        XCTAssertNil(try XCTUnwrap(rows.first { $0.field == "f" }).label)
        XCTAssertEqual(rows.first { $0.field == "toggle" }?.label,"h")
        XCTAssertTrue(layout.content.contains("title"))
    }
    @MainActor func testTasteImportIsAtomicAndScoped() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { XCTAssertNoThrow(try FileManager.default.removeItem(at:folder)) }
        let store = TasteStore(folder:folder), a = UUID(), b = UUID()
        XCTAssertNil(store.problem)
        var preference = ControlTaste()
        preference.hidden = ["save"]; preference.tools = ["find","redo"]; preference.hold = "find"
        preference.names = ["find":"Search…"]; preference.density = .expanded; preference.sizes = ["find":.large]
        XCTAssertTrue(store.save(preference,a,"Mousepad"))
        let bytes = store.export()
        XCTAssertEqual(store.change,1)
        XCTAssertEqual(TasteStore(folder:folder).load(a,"MOUSEPAD"),preference)
        XCTAssertTrue(store.reset(a,"mousepad"))
        XCTAssertEqual(store.load(a,"mousepad"),ControlTaste())
        XCTAssertTrue(store.save(preference,b,"mousepad"))
        let external = folder.appending(path:"import.json")
        try bytes.write(to:external)
        try store.import(external)
        try Data(repeating:0,count:1_048_577).write(to:external)
        XCTAssertThrowsError(try store.import(external))
        XCTAssertEqual(store.load(a,"mousepad"),preference)
        XCTAssertEqual(store.load(b,"mousepad"),preference)
        XCTAssertEqual(store.load(a,"gedit"),ControlTaste())
        let good = store.export(), count = store.change
        let json = String(decoding:bytes,as:UTF8.self)
        for bad in [Data(),Data(repeating:0,count:1_048_577),Data(#"{"version":2,"entries":[]}"#.utf8),
                    Data(json.replacingOccurrences(of:"\"touch\":44",with:"\"touch\":-20").utf8),
                    Data(json.replacingOccurrences(of:"Search…",with:String(repeating:"A",count:257)).utf8),
                    Data(json.replacingOccurrences(of:"\"version\":1",with:"\"version\":99").utf8)] {
            XCTAssertThrowsError(try store.import(bad))
            XCTAssertEqual(store.export(),good); XCTAssertEqual(store.change,count)
        }
        preference.tools = ["save","save"]
        XCTAssertFalse(store.save(preference,b,"mousepad")); XCTAssertNotNil(store.problem)
        XCTAssertEqual(TasteStore(folder:folder).export(),good)
    }
    @MainActor func testPressAndFocusRequests() async throws {
        var sent:[DotValue] = []
        let link = NativeLink { if let message = DotValue.read(String(decoding:$0,as:UTF8.self)) { sent.append(message) } }
        let program = NativeProgram(win:1,pid:1,program:"mousepad",kit:.gtk3,link:link)
        defer { program.detach(); link.ended() }
        program.receive(["t":"put","nodes":[raw("go","Save","button"),raw("step","","spin"),raw("field","","entry")]])
        program.press("go"); program.press("go")
        XCTAssertEqual(sent.count,1)
        let first = try XCTUnwrap(sent.last?["n"])
        let done:DotValue = ["t":"done","n":first]
        link.heard(Data((done.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(80))
        program.press("go"); program.press("go",again:true)
        XCTAssertEqual(sent.count,3)
        let late:DotValue = ["t":"done","n":try XCTUnwrap(sent.dropFirst().first?["n"]),"error":"Stale"]
        link.heard(Data((late.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertNil(program.trouble)
        let refusal:DotValue = ["t":"done","n":try XCTUnwrap(sent.dropFirst(2).first?["n"]),"error":"Cannot write"]
        link.heard(Data((refusal.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(program.trouble?.id,"go"); XCTAssertEqual(program.trouble?.text,"Cannot write")
        program.press("step"); program.press("step")
        XCTAssertEqual(sent.count,5)
        program.focus("step"); program.focus("field"); program.focus("field")
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(sent.filter { $0["do"] == "focus" }.map { $0["id"] },["field"])
        let calculator = NativeProgram(win:2,pid:2,program:"calc.exe",kit:.gtk3,link:link)
        calculator.receive(["t":"put","nodes":[raw("seven","7","button")]])
        calculator.press("seven"); calculator.press("seven")
        XCTAssertEqual(sent.filter { $0["id"] == "seven" }.count,2)
        calculator.detach()
    }
    @MainActor func testOptimismAndStaleFailure() async throws {
        var sent:[DotValue] = []
        let link = NativeLink { if let message = DotValue.read(String(decoding:$0,as:UTF8.self)) { sent.append(message) } }
        let program = NativeProgram(win:1,pid:1,program:"mousepad",kit:.gtk3,link:link)
        defer { program.detach(); link.ended() }
        program.receive(["t":"put","nodes":[raw("level","","spin",nil,0,["v":0])]])
        program.set("level",1); program.set("level",2)
        let stale:DotValue = ["t":"done","n":try XCTUnwrap(sent.first?["n"]),"error":"Late"]
        link.heard(Data((stale.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertNil(program.trouble); XCTAssertEqual(program.value("level"),2)
        let refused:DotValue = ["t":"done","n":try XCTUnwrap(sent.last?["n"]),"error":"Invalid value"]
        link.heard(Data((refused.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(program.trouble?.text,"Invalid value"); XCTAssertEqual(program.value("level"),0)
        let date = program.trouble?.time
        program.set("level",3)
        try await Task.sleep(for:.milliseconds(1650))
        XCTAssertNotEqual(date,program.trouble?.time); XCTAssertEqual(program.value("level"),0)
        XCTAssertEqual(program.trouble?.id,"level")
    }
}

extension NativeSenseTests {
    func testContextUsesOnlyMenuCommandsAndCurrentValues() {
        let field = PartNode(raw("check","Show Hidden Files","check","form"))!
        let form = PartNode(raw("form","","box"))!
        let original = item("Paste"), updated = item("Paste","item",["off":true])
        let plan = MenuSense.plan([[original]],.init(place:.context(onItem:false),role:.files,chosen:0),
                                  find:{ ["form":form,"Paste":updated][$0] },kids:{ _ in false },extra:[field])
        XCTAssertEqual(plan.groups.flatMap { $0 }.map(\.id),["Paste"])
        XCTAssertEqual(plan.groups.first?.first?.reason,"The clipboard is empty.")
        let popup = menu([[item("Copy"),item("Cut"),item("Paste")]],.popup,nil)
        XCTAssertEqual(popup.quick.map(\.id),["Cut","Copy","Paste"])
        XCTAssertTrue(popup.groups.isEmpty)
    }
    @MainActor func testNewerPreferencesSurviveOrdinarySave() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { XCTAssertNoThrow(try FileManager.default.removeItem(at:folder)) }
        let file = folder.appending(path:"controls.json"), incoming = Data(#"{"version":999,"entries":[]}"#.utf8)
        try incoming.write(to:file)
        let store = TasteStore(folder:folder)
        XCTAssertNotNil(store.problem)
        XCTAssertFalse(store.save(ControlTaste(),UUID(),"code"))
        XCTAssertEqual(try Data(contentsOf:file),incoming)
        XCTAssertTrue(store.reset()); XCTAssertNil(store.problem)
        XCTAssertNil(TasteStore(folder:folder).problem)
    }
    @MainActor func testPressTimeoutAndRetryWindow() async throws {
        var count = 0
        let link = NativeLink { _ in count += 1 }
        let program = NativeProgram(win:2,pid:2,program:"unknown",kit:.gtk3,link:link)
        defer { program.detach(); link.ended() }
        program.receive(["t":"put","nodes":[raw("go","Open","button")]])
        program.press("go"); program.press("go")
        XCTAssertEqual(count,1)
        try await Task.sleep(for:.milliseconds(400))
        program.press("go"); XCTAssertEqual(count,2)
        let start = ContinuousClock.now
        while program.trouble == nil && start.duration(to:.now) < .seconds(12) {
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertEqual(program.trouble?.id,"go")
        XCTAssertGreaterThanOrEqual(start.duration(to:.now),.milliseconds(9900))
        XCTAssertFalse(try XCTUnwrap(program.trouble?.text).isEmpty)
    }
    @MainActor func testReadOnlyTextRefusalPreservesDraft() async throws {
        var last:DotValue?
        let link = NativeLink { last = DotValue.read(String(decoding:$0,as:UTF8.self)) }
        let program = NativeProgram(win:3,pid:2,program:"mousepad",kit:.gtk3,link:link)
        defer { program.detach(); link.ended() }
        program.receive(["t":"put","nodes":[raw("t","","text")]])
        program.receive(["t":"text","id":"t","rev":1,"from":0,"to":0,"put":"A","size":1])
        program.edit("t",from:1,to:1,put:"B")
        let refusal:DotValue = ["t":"done","n":try XCTUnwrap(last?["n"]),"error":"This range is read only."]
        link.heard(Data((refusal.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(program.trouble?.id,"t")
        XCTAssertEqual(program.texts["t"]?.text,"A")
        XCTAssertEqual(program.texts["t"]?.recovery,"AB")
        XCTAssertEqual(program.texts["t"]?.pending,false)
    }
}
