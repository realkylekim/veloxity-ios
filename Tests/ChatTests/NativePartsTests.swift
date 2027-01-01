import Combine
import CoreGraphics
import XCTest
@testable import Veloxity

private func part(_ id:String,_ kind:String,_ parent:String? = nil,_ at:Int = 0,_ values:[String:DotValue] = [:]) -> DotValue {
    var fields = values
    fields["kind"] = .text(kind); fields["at"] = .number(Double(at)); fields["id"] = .text(id)
    fields["in"] = parent.map(DotValue.text)
    return .object(fields)
}

private func built(_ parts:[DotValue]) -> PartTree {
    var tree = PartTree()
    XCTAssertTrue(tree.apply(["nodes":.list(parts),"full":true]).accepted)
    XCTAssertEqual(tree.count,parts.count); XCTAssertTrue(tree.waiting.isEmpty)
    return tree
}

private let bar = [
    part("root","window",nil,0,["rect":[0,0,960,720]]),part("box","box","root",0,["side":"column"]),
    part("menus","menubar","box"),part("file","item","menus",0,["name":"File","submenu":true,"filled":true]),
    part("files","menu","file"),part("open","item","files",0,["name":"Open…","keys":"Ctrl+O"]),
    part("line","separator","files",1),part("exit","item","files",2,["name":"Quit","keys":"Ctrl+Q"]),
    part("edit","item","menus",1,["name":"Edit","submenu":true]),part("tools","toolbar","box",1),
    part("status","status","box",4,["text":"Ready","rect":[0,700,960,20]])
]

// Mousepad's document notebook contains a scrolled source view per page.
private let mousepad = bar + [
    part("print","button","tools",0,["name":"Save","icon":"document-print"]),
    part("new","button","tools",1,["name":"New","icon":"document-new-symbolic"]),
    part("save","button","tools",2,["name":"儲存","icon":"document-save-symbolic"]),
    part("undo","button","tools",3,["name":"Undo","off":true,"icon":"edit-undo"]),
    part("redo","button","tools",4,["name":"Redo","icon":"edit-redo"]),
    part("cut","button","tools",5,["name":"Cut","icon":"edit-cut"]),
    part("copy","button","tools",6,["name":"Copy","icon":"edit-copy"]),
    part("book","tabs","box",2,["n":0]),part("doc","page","book",0,["name":"notes.txt"]),
    part("scroll","scroll","doc"),part("body","text","scroll",0,["rect":[0,90,960,560]]),
    part("findbar","box","box",3),part("find","search","findbar",0,["hint":"Find"]),
    part("next","button","findbar",1,["name":"Next"])
]

private let columns:DotValue = [
    ["name":"","kind":"icon"],["name":"Size","kind":"text"],["name":"Name","kind":"text","edit":true],
    ["name":"Type","kind":"text"],["name":"Modified","kind":"text"]
]
private let places = [
    part("places","sidebar","split"),part("locations","tree","places",0,["total":9,"tree":true]),
    part("folder","scroll","split",1),part("items","table","folder",0,["cols":columns,"many":true,"total":1834])
]
private let pcmanfm = bar + [
    part("back","button","tools",0,["icon":"go-previous"]),part("up","button","tools",1,["icon":"go-up"]),
    part("address","entry","tools",2,["text":"/home/dot"]),
    part("folders","tabs","box",2),part("home","page","folders",0,["name":"dot"]),part("split","split","home")
] + places
private let actions = [
    part("actions","box","box",5,["side":"row"]),part("cancel","button","actions",0,["name":"Cancel","keys":"Escape"]),
    part("accept","button","actions",1,["name":"Open","default":true])
]
private let chooser = [
    part("root","window"),part("box","box","root"),part("path","box","box"),
    part("crumb","toggle","path",0,["name":"Documents","v":true]),part("split","split","box",1),
    part("preview","picture","split",2,["rect":[620,0,120,380]]),
    part("filter","combo","box",2,["opts":["All files","Text files"],"n":0])
] + places + actions
private let message = [
    part("root","window"),part("box","box","root"),part("icon","image","box",0,["icon":"dialog-warning"]),
    part("question","label","box",1,["text":"Save changes to notes.txt?","bold":true,"wrap":true]),
    part("discard","button","actions",1,["name":"Discard","danger":true])
] + actions.dropLast() + [part("accept","button","actions",2,["name":"Save","default":true])]
private let preferences = [
    part("root","window"),part("box","box","root"),part("tabs","tabs","box",0,["n":0]),
    part("view","page","tabs",0,["name":"View"]),part("grid","grid","view"),
    part("heading","label","grid",0,["text":"Display","bold":true]),
    part("tabLabel","label","grid",1,["text":"Tab width","rect":[10,40,100,26]]),
    part("fontLabel","label","grid",2,["text":"Font","rect":[10,90,100,26]]),
    part("tab","spin","grid",3,["rect":[140,40,60,26],"least":1,"most":32,"step":1,"v":4]),
    part("font","font","grid",4,["rect":[140,90,100,26]]),
    part("wrap","check","grid",5,["name":"Wrap long lines","v":false]),
    part("line","box","view",1,["side":"row"]),part("style","label","line",0,["text":"Style","keys":"Alt+S"]),
    part("choice","combo","line",1,["opts":["Classic","Light","Dark"],"n":1]),
    part("editor","page","tabs",1,["name":"Editor"]),part("files","page","tabs",2,["name":"Files"]),
    part("close","button","box",3,["name":"Close","keys":"Escape"])
]

final class NativePartsTests:XCTestCase {
    /// The places of the keys of a real calculator, as the program gave them.
    func testKeysStandWhereTheProgramHasThem() throws {
        let keys:[(String,String,[Int])] = [("<-","top",[298,137,42,34]),("C","top",[199,137,42,34]),("AC","top",[247,137,45,34]),("%","low",[278,263,62,34]),("sqrt","low",[278,223,62,34]),("=","low",[278,303,62,74]),("2","low",[74,303,62,34]),("1","low",[6,303,62,34]),(".","low",[74,343,62,34]),("0","low",[6,343,62,34]),("(","low",[6,183,62,34]),(")","low",[74,183,62,34]),("MS","low",[142,183,62,34]),("MR","low",[210,183,62,34]),("M+","low",[278,183,62,34]),("*","low",[210,263,62,34]),("+/-","low",[142,343,62,34]),("+","low",[210,343,62,34]),("-","low",[210,303,62,34]),("3","low",[142,303,62,34]),("6","low",[142,263,62,34]),("5","low",[74,263,62,34]),("4","low",[6,263,62,34]),("/","low",[210,223,62,34]),("9","low",[142,223,62,34]),("8","low",[74,223,62,34]),("7","low",[6,223,62,34])]
        func node(_ id:String,_ kind:String,_ up:String?,_ name:String,_ rect:[Int],_ at:Int) -> DotValue { .object(["id":.text(id),"kind":.text(kind),"at":.number(Double(at)),"name":.text(name),"rect":.list(rect.map { .number(Double($0)) })].merging(up.map { ["in":.text($0)] } ?? [:]) { a,_ in a }) }
        var tree = PartTree()
        tree.apply(([node("w","window",nil,"calc",[0,0,346,383],0),node("top","grid","w","",[6,137,334,34],0),node("low","grid","w","",[6,183,334,194],1)] + keys.enumerated().map { node("k\($0.offset)","toggle",$0.element.1,$0.element.0,$0.element.2,$0.offset) }).compactMap(PartNode.init),full:true)
        let plan = AdaptiveLayoutEngine.plan(tree,size:CGSize(width:400,height:700),sizeClass:.compact,program:"galculator")
        let pad = try XCTUnwrap(plan.pads.first(where:\.isPad)), row = try XCTUnwrap(plan.pads.first { !$0.isPad })
        XCTAssertEqual([pad.columns,pad.rows,pad.keys.count,row.keys.count],[5,5,24,3])
        func at(_ name:String) -> NativePad.Key? { pad.keys.first { tree[$0.id]?.name == name } }
        XCTAssertEqual(at("7").map { [$0.column,$0.row] },[0,1]); XCTAssertEqual(at("=").map { [$0.column,$0.row,$0.wide,$0.high] },[4,3,1,2]); XCTAssertEqual(at("+").map { [$0.column,$0.row] },[3,4])
        XCTAssertEqual(row.keys.compactMap { tree[$0.id]?.name },["C","AC","<-"])
        XCTAssertEqual(KeyFace.text("sqrt"),"√")
        // Two buttons that lie on each other, or one below the other, are no pad.
        XCTAssertNil(NativePad([tree["k0"]!,tree["k0"]!]))
    }
    func testValidation() throws {
        var raw:[String:DotValue] = ["id":"a","kind":"future","at":0]
        XCTAssertEqual(PartNode(.object(raw))?.kind,.other)
        let invalid:[String:DotValue] = ["id":"","in":42,"at":.number(0.25),"kind":false,"least":.number(.nan),
            "most":.number(.infinity),"step":0,"total":-1,"side":"across","group":"","digits":999,"level":-2,
            "focus":0,"secret":"yes","edit":.none,"rect":[1,2,-1,4],"v":[false],"opts":["valid",0],
            "cols":[["kind":"wrong","name":"Date"]],"keys":.text(String(repeating:"a",count:513))]
        for (key,bad) in invalid {
            let previous = raw[key]; raw[key] = bad
            XCTAssertNil(PartNode(.object(raw)),key); raw[key] = previous
        }
        XCTAssertNil(PartRow(["k":"1","c":["ok",42]]))
        XCTAssertNil(PartRow(["k":"1","c":[],"v":.number(.nan)]))
        let row = try XCTUnwrap(PartRow(["k":"0:3","c":["Documents"],"deep":1,"kids":true,"check":false,"open":true]))
        XCTAssertEqual(row.check,false); XCTAssertTrue(row.kids && row.open)
    }

    func testOrderingOrphansCyclesCutsAndSequence() {
        var tree = PartTree()
        tree.apply(["nodes":[part("b","label","root",1),part("a","button","root")],"seq":1])
        XCTAssertEqual(tree.waiting,["a","b"]); XCTAssertTrue(tree.roots.isEmpty)
        let attached = tree.apply(["nodes":[part("root","window")],"seq":2])
        XCTAssertEqual(attached.ids,["root","a","b"]); XCTAssertEqual(tree.children(of:"root"),["a","b"])
        let update = tree.apply(["nodes":[part("a","button","root",0,["name":"Apply"])],"seq":3])
        XCTAssertEqual(update.ids,["a"]); XCTAssertFalse(update.structure)
        XCTAssertFalse(tree.apply(["seq":2,"full":true,"nodes":[]]).accepted)
        XCTAssertFalse(tree.apply(["full":true,"nodes":[["kind":"window"]]]).accepted)
        XCTAssertEqual(tree.count,3)
        tree.apply(["nodes":[part("root","box","a")]])
        XCTAssertEqual(tree.waiting.count,3); XCTAssertTrue(tree.subtree("a").isEmpty)
        tree.apply(["nodes":[part("a","window")],"cut":["root"]])
        XCTAssertEqual(tree.roots,["a"]); XCTAssertEqual(tree.count,1)
        tree.apply(["nodes":[part("b","window")],"full":true])
        XCTAssertNil(tree["a"]); XCTAssertEqual(tree.roots,["b"])
    }

    func testBoundedAndDeep() {
        var tree = PartTree()
        var chain:[DotValue] = []
        for i in 0..<6000 { chain.append(part(String(i),"box",i == 0 ? nil : String(i-1))) }
        XCTAssertTrue(tree.apply(["nodes":.list(chain)]).accepted)
        XCTAssertFalse(tree.apply(["nodes":[part("overflow","box")]]).accepted)
        XCTAssertEqual(tree.ordered.count,6000); XCTAssertEqual(tree.subtree("1").count,5999)
        tree.apply(["cut":["0"]]); XCTAssertEqual(tree.count,0)
    }

    func testFuzzPuts() {
        var state:UInt64 = 1919, tree = PartTree()
        func draw(_ n:Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 32) % n
        }
        for i in 0..<1200 {
            let id = String(draw(96)), p = draw(6) == 0 ? nil : String(draw(96))
            let bad:[DotValue] = [.none,[],true,["at":.number(.infinity)],part(id,"box",id),part(id,"label",p,-1)]
            let node = draw(4) == 0 ? bad[draw(bad.count)] : part(id,"box",p,draw(5))
            tree.apply(["nodes":[node],"cut":draw(5) == 0 ? [.text(String(draw(96)))] : [],"full":.flag(i % 197 == 0)])
            let ids = tree.ordered.map(\.id)
            XCTAssertEqual(ids.count,Set(ids).count); XCTAssertEqual(ids.count + tree.waiting.count,tree.count)
            for parent in ids {
                let children = tree.children(of:parent)
                XCTAssertTrue(children.allSatisfy { tree.parent(of:$0)?.id == parent })
                XCTAssertEqual(children.compactMap { tree[$0]?.at },children.compactMap { tree[$0]?.at }.sorted())
            }
        }
    }


    func testOffsetsAndRebase() throws {
        let text = "a😀e\u{301}\r\n👩‍💻"
        for i in 0...text.unicodeScalars.count {
            for j in i...text.unicodeScalars.count {
                let r = try XCTUnwrap(GuestText.utf16(i..<j,in:text))
                XCTAssertEqual(GuestText.scalars(r,in:text),i..<j)
            }
        }
        XCTAssertNil(GuestText.scalars(NSRange(location:2,length:0),in:text))
        XCTAssertNil(GuestText.scalars(NSRange(location:NSNotFound,length:Int.max),in:text))
        XCTAssertEqual(GuestText.utf16(1..<2,in:text),NSRange(location:1,length:2))
        var state = GuestText()
        XCTAssertTrue(state.receive(["from":0,"to":0,"put":"abc","size":3,"rev":1]))
        XCTAssertTrue(state.edit(2..<2,put:"😀")); XCTAssertTrue(state.edit(3..<3,put:"!"))
        XCTAssertTrue(state.receive(["from":0,"to":1,"put":"AA","size":4,"rev":2]))
        XCTAssertEqual(state.text,"AAb😀!c"); XCTAssertEqual(state.selection,5..<5)
        state.resync()
        XCTAssertTrue(state.receive(["from":0,"to":0,"put":"X AAbc","size":6,"rev":3]))
        XCTAssertEqual(state.text,"X AAb😀!c")
        XCTAssertTrue(state.receive(["from":5,"to":5,"put":"😀","size":7,"rev":4]))
        XCTAssertTrue(state.receive(["from":6,"to":6,"put":"!","size":8,"rev":5]))
        XCTAssertFalse(state.pending)
        state.edit(1..<4,put:"local")
        state.receive(["from":1,"to":4,"put":"guest","rev":6,"size":10])
        XCTAssertEqual(state.recovery,"Xlocalb😀!c"); XCTAssertEqual(state.text,"Xguestb😀!c")
    }

    func testFitAndKnownPrograms() {
        let full = CapabilityDetector.detect(built(mousepad))
        XCTAssertEqual(full.fit,.whole); XCTAssertTrue(full.menus && full.toolbars && full.text)
        let partial = CapabilityDetector.detect(built(mousepad + [part("draw","canvas","scroll",1,["rect":[0,90,480,560]])]))
        XCTAssertEqual(partial.fit,.frame); XCTAssertEqual(partial.unsupported.map(\.id),["draw"])
        XCTAssertEqual(partial.understood,300.0 / 720.0,accuracy:0.0001)
        XCTAssertEqual(CapabilityDetector.detect(built([part("w","window"),part("drawing","canvas","w")])).fit,.none)
        XCTAssertFalse(CapabilityDetector.detect(built(chooser),dialog:true).dialogs)
        XCTAssertFalse(CapabilityDetector.detect(built([part("table","table")])).lists)
        for fit in [Fit.none,.frame] {
            for mode in [NativeMode.automatic,.original,.native,.hybrid] {
                let result = choose(mode,fit:fit,sizeClass:.compact,input:.touch,program:"mousepad")
                XCTAssertNotEqual(result.presentation,.native); XCTAssertFalse(result.reason.isEmpty)
                if mode == .native { XCTAssertEqual(result.presentation,.hybrid) }
            }
        }
        XCTAssertEqual(ProgramKnowledge.role(desktopID:"org.xfce.mousepad.desktop"),.editor)
        XCTAssertEqual(ProgramKnowledge.role(windowClass:"Thunar"),.files)
        XCTAssertEqual(ProgramKnowledge.role(executable:"/usr/bin/xterm"),.terminal)
        XCTAssertNil(ProgramKnowledge.role("notes.txt — Mousepad"))
    }

    func testReachableAcrossFixtures() {
        for fixture in [pcmanfm,mousepad,preferences,chooser,message] {
            let tree = built(fixture)
            let required = Set(tree.visible.filter { $0.kind.isPressable }.map(\.id))
            for sizeClass in [NativeSizeClass.compact,.regular] {
                for fold in [NativeFold.none,.book(x:405),.desk(y:360)] {
                    for large in [true,false] {
                        let size = CGSize(width:sizeClass == .compact && fold == .none ? 390 : 1024,height:740)
                        let plan = AdaptiveLayoutEngine.plan(tree,size:size,sizeClass:sizeClass,accessibility:large,fold:fold,program:"mousepad")
                        var routed = Set(plan.sidebar + plan.content + plan.detail)
                        routed.formUnion(plan.toolbar + plan.overflow + plan.status + plan.find)
                        routed.formUnion(plan.actions.map(\.id))
                        for menu in plan.menus { routed.formUnion(menu.commands.map(\.id)) }
                        XCTAssertEqual(required.subtracting(routed),[])
                        for pane in plan.panes { XCTAssertTrue(CGRect(origin:.zero,size:size).contains(pane)) }
                        if fold != .none {
                            XCTAssertEqual(plan.panes.count,2)
                            XCTAssertFalse(plan.panes[0].intersects(plan.panes[1]))
                        }
                    }
                }
            }
        }
    }

    func testAdaptivePlans() {
        let size = CGSize(width:390,height:760)
        let editor = AdaptiveLayoutEngine.plan(built(mousepad),size:size,sizeClass:.compact,program:"mousepad")
        XCTAssertEqual(editor.toolbar,["save","undo","redo","new","open"]); XCTAssertTrue(editor.overflow.contains("print"))
        XCTAssertEqual(editor.find,["find"]); XCTAssertEqual(editor.fills,["body"]); XCTAssertTrue(editor.quietStatus)
        XCTAssertEqual(editor.menus.flatMap(\.commands).first { $0.id == "open" }?.keys,"Ctrl+O")
        let files = AdaptiveLayoutEngine.plan(built(pcmanfm),size:size,sizeClass:.compact)
        XCTAssertEqual(files.navigation,.stack([.sidebar,.content])); XCTAssertTrue(files.tables.last?.asRows == true)
        let pad = AdaptiveLayoutEngine.plan(built(chooser),size:CGSize(width:1200,height:800),sizeClass:.regular)
        XCTAssertEqual(pad.navigation,.columns([.sidebar,.content,.detail]))
        let prefs = AdaptiveLayoutEngine.plan(built(preferences + (3...6).map { part("p\($0)","page","tabs",$0) }),size:size,sizeClass:.compact)
        XCTAssertEqual(prefs.tabs.first?.asList,true)
        let fields = prefs.forms.flatMap(\.rows)
        XCTAssertEqual(fields.first { $0.field == "tab" }?.label,"tabLabel")
        XCTAssertEqual(fields.first { $0.field == "choice" }?.label,"style")
        let prompt = AdaptiveLayoutEngine.plan(built(message),size:size,sizeClass:.compact)
        XCTAssertEqual(prompt.actions.filter(\.isDefault).map(\.id),["accept"])
        XCTAssertEqual(prompt.actions.filter(\.cancel).map(\.id),["cancel"])
        XCTAssertEqual(prompt.actions.filter(\.destructive).map(\.id),["discard"])
    }

    @MainActor func testPreferences() throws {
        let key = "NativePartsTests." + UUID().uuidString, computer = UUID()
        let store = try XCTUnwrap(UserDefaults(suiteName:key))
        defer { store.removePersistentDomain(forName:key) }
        NativeTaste.save(.native,computer,"Mousepad",store)
        XCTAssertEqual(NativeTaste.load(computer,"mousepad",store),.native)
        XCTAssertEqual(NativeTaste.load(UUID(),"mousepad",store),.automatic)
        NativeTaste.save(.automatic,computer,"Mousepad",store)
        XCTAssertEqual(NativeTaste.load(computer,"Mousepad",store),.automatic)
    }
}

extension NativePartsTests {
    @MainActor func testLinkWindowRowsAndOptimism() async throws {
        var sent:[DotValue] = []
        let link = NativeLink { data in
            XCTAssertEqual(data.last,10)
            if let value = try? JSONDecoder().decode(DotValue.self,from:data) { sent.append(value) }
        }
        defer { link.ended() }
        let lines:[DotValue] = [
            ["t":"hello","version":1],["t":"app","win":123,"pid":45,"program":"pcmanfm","kit":"gtk3"],
            ["t":"put","win":123,"seq":1,"nodes":.list(pcmanfm + [part("flag","switch","box",6,["v":false,"name":"顯示"])])]
        ]
        let data = Data(("broken\n" + lines.map(\.line).joined(separator:"\n") + "\n").utf8)
        await Task.detached { for byte in data { link.heard(Data([byte])) } }.value
        try await Task.sleep(for:.milliseconds(100))
        let window = try XCTUnwrap(link.programs[123])
        XCTAssertTrue(link.ready); XCTAssertEqual(window.tree["flag"]?.name,"顯示")
        var changes:[Set<String>] = []
        let listener = window.changedIDs.sink { changes.append($0) }
        defer { listener.cancel() }
        window.need(rows:50..<80,of:"items"); window.need(rows:75..<120,of:"items")
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(sent.count,1); XCTAssertEqual(sent.first?["count"],70)
        window.receive(["t":"rows","id":"items","from":50,"total":1834,"rows":[
            ["k":"50","c":["","3","My notes from yesterday.txt","Text","Mon"]]]])
        XCTAssertEqual(window.rows["items"]?[50]?.key,"50")
        XCTAssertEqual(window.rows["items"]?.items.count,1)
        let plan = AdaptiveLayoutEngine.plan(window.tree,size:CGSize(width:380,height:720),sizeClass:.compact,rows:window.rows)
        XCTAssertEqual(plan.tables.last?.title,2); XCTAssertEqual(plan.tables.last?.details,[0,1,3,4])
        window.set("flag",true); XCTAssertEqual(window.value("flag"),true)
        let n = try XCTUnwrap(sent.last?["n"])
        window.pick("folders",2); XCTAssertEqual(sent.last?["n"],2)
        let rejected:DotValue = ["t":"done","n":n,"error":"Disabled"]
        link.heard(Data((rejected.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(window.value("flag"),false)
        window.set("flag",true)
        try await Task.sleep(for:.milliseconds(1600))
        XCTAssertEqual(window.value("flag"),false)
        window.set("flag",true)
        window.receive(["t":"put","seq":2,"nodes":[part("flag","switch","box",6,["v":true])]])
        XCTAssertEqual(window.value("flag"),true)
        XCTAssertEqual(changes.last,["flag"])
        window.receive(["t":"menu","id":"popup","at":[4,5],"nodes":[part("popup","menu"),part("paste","item","popup")]])
        XCTAssertEqual(window.contextMenu?.tree.children(of:"popup"),["paste"])
        window.closeMenu(); XCTAssertEqual(sent.last?["id"],"popup")
        window.receive(["t":"menu","id":"popup","gone":true]); XCTAssertNil(window.contextMenu)
        link.heard(Data("{\"t\":\"gone\",\"win\":123}\n".utf8))
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertTrue(link.programs.isEmpty)
    }

    @MainActor func testStaleEditAndQueuedTyping() async throws {
        var sent:[DotValue] = []
        let link = NativeLink { if let value = try? JSONDecoder().decode(DotValue.self,from:$0) { sent.append(value) } }
        defer { link.ended() }
        let app:DotValue = ["t":"app","win":123,"pid":45,"program":"mousepad","kit":"gtk3"]
        link.heard(Data((app.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(60))
        let window = try XCTUnwrap(link.programs[123])
        window.receive(["t":"put","seq":1,"nodes":.list(mousepad)])
        window.receive(["t":"text","id":"body","from":0,"to":0,"put":"Hi","rev":1,"size":2])
        window.edit("body",from:2,to:2,put:"😀")
        window.edit("body",from:3,to:3,put:"!")
        XCTAssertEqual(sent.count,1)
        let n = try XCTUnwrap(sent.first?["n"])
        let lines:[DotValue] = [
            ["t":"done","n":n,"error":"The text changed."],
            ["t":"text","id":"body","from":0,"to":0,"put":"Oh Hi","rev":3,"size":5]
        ]
        link.heard(Data((lines.map(\.line).joined(separator:"\n") + "\n").utf8))
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(sent.count,2); XCTAssertEqual(sent.last?["rev"],3); XCTAssertEqual(sent.last?["from"],5)
        window.receive(["t":"text","id":"body","from":5,"to":5,"put":"😀","rev":4,"size":6])
        XCTAssertEqual(sent.count,3); XCTAssertEqual(sent.last?["put"],"!"); XCTAssertEqual(sent.last?["from"],6)
        XCTAssertEqual(window.texts["body"]?.text,"Oh Hi😀!")
    }

    @MainActor func testAsyncCommandAndEnd() async throws {
        var sent:[DotValue] = []
        let link = NativeLink { if let line = try? JSONDecoder().decode(DotValue.self,from:$0) { sent.append(line) } }
        let first = Task { try await link.command(["do":"focus","id":"1"]) }
        try await Task.sleep(for:.milliseconds(20))
        let n = try XCTUnwrap(sent.last?["n"])
        let done:DotValue = ["t":"done","n":n]
        link.heard(Data((done.line + "\n").utf8))
        let answer = try await first.value
        XCTAssertEqual(answer,done)
        let second = Task { try await link.command(["do":"focus","id":"2"]) }
        try await Task.sleep(for:.milliseconds(20))
        link.ended(); link.ended()
        do { _ = try await second.value; XCTFail("Expected a closed connection") }
        catch { XCTAssertEqual(error as? ComputerFault,.lost) }
    }

    @MainActor func testCommandTimeout() async {
        let link = NativeLink { _ in }
        defer { link.ended() }
        let start = ContinuousClock.now
        do { try await link.command(["do":"focus","id":"1"]); XCTFail("Expected a timeout") }
        catch { XCTAssertEqual(error as? ComputerFault,.timeout) }
        XCTAssertGreaterThanOrEqual(start.duration(to:.now),.seconds(10))
    }
}

extension NativePartsTests {
    @MainActor func testEntryDeltaAfterPutAndFullBufferEcho() {
        let link = NativeLink { _ in }
        defer { link.ended() }
        let program = NativeProgram(win:1,pid:2,program:"pcmanfm",kit:.gtk3,link:link)
        program.receive(["t":"put","nodes":[part("path","entry",nil,0,["text":"dot"])]])
        program.receive(["t":"text","id":"path","rev":1,"from":0,"to":0,"size":3,"put":"dot"])
        program.receive(["t":"put","nodes":[part("path","entry",nil,0,["text":"dot/"])]])
        program.receive(["t":"text","id":"path","rev":2,"from":3,"to":3,"size":4,"put":"/"])
        XCTAssertEqual(program.texts["path"]?.text,"dot/"); XCTAssertEqual(program.texts["path"]?.revision,2)
        program.edit("path",from:4,to:4,put:"a")
        program.receive(["t":"text","id":"path","rev":3,"from":0,"to":4,"size":5,"put":"dot/a"])
        XCTAssertEqual(program.texts["path"]?.text,"dot/a"); XCTAssertEqual(program.texts["path"]?.pending,false)
        program.receive(["t":"put","nodes":[part("path","entry",nil,0,["secret":true])]])
        XCTAssertNil(program.texts["path"])
    }

    func testDirectNotebookPagesAndLazyMenu() {
        let tree = built([part("w","window"),part("tabs","tabs","w",0,["opts":["One","Two"],"n":0]),
                          part("scroller","scroll","tabs"),part("area","text","scroller"),part("grid","grid","tabs",1),
                          part("button","button","grid",0,["name":"Refresh"]),part("bar","menubar","w",1),
                          part("recent","item","bar",0,["name":"Recent files","submenu":true]),part("lazy","menu","recent")])
        let plan = AdaptiveLayoutEngine.plan(tree,size:CGSize(width:390,height:750),sizeClass:.compact)
        XCTAssertEqual(plan.pageOf["area"],"scroller"); XCTAssertEqual(plan.pageOf["button"],"grid")
        let report = CapabilityDetector.detect(tree,texts:[:])
        XCTAssertEqual(report.fit,.frame); XCTAssertTrue(report.menus); XCTAssertFalse(report.text)
        var buffer = GuestText()
        buffer.receive(["rev":1,"from":0,"to":0,"put":"One","size":3])
        XCTAssertEqual(CapabilityDetector.detect(tree,texts:["area":buffer]).fit,.whole)
    }

    func testAreaOverlappingAndClipped() {
        var nodes = [part("w","window",nil,0,["rect":[0,0,100,100]])]
        for i in 0..<64 {
            nodes.append(part("r\(i)","label","w",i,["text":"Text","rect":[-5,.number(Double(i)),105,50]]))
        }
        nodes.append(part("overlay","canvas","w",65,["rect":[25,25,50,50]]))
        XCTAssertEqual(CapabilityDetector.detect(built(nodes)).understood,0.75,accuracy:0.0001)
    }
}

extension NativePartsTests {
    @MainActor func testAcknowledgementWithoutTextRequestsSnapshot() async throws {
        var sent:[DotValue] = []
        let link = NativeLink { if let line = try? JSONDecoder().decode(DotValue.self,from:$0) { sent.append(line) } }
        defer { link.ended() }
        let window = NativeProgram(win:7,pid:2,program:"mousepad",kit:.gtk3,link:link)
        window.receive(["t":"put","nodes":[part("body","text")]])
        window.receive(["t":"text","id":"body","rev":1,"from":0,"to":0,"size":1,"put":"A"])
        window.edit("body",from:1,to:1,put:"B")
        window.edit("body",from:2,to:2,put:"C")
        let n = try XCTUnwrap(sent.first?["n"])
        let done:DotValue = ["t":"done","n":n]
        link.heard(Data((done.line + "\n").utf8))
        try await Task.sleep(for:.milliseconds(1200))
        XCTAssertEqual(sent.last?["do"],"open")
        window.receive(["t":"text","id":"body","rev":2,"from":0,"to":0,"size":2,"put":"AB"])
        XCTAssertEqual(sent.last?["put"],"C"); XCTAssertEqual(sent.last?["rev"],2)
        XCTAssertEqual(window.texts["body"]?.text,"ABC")
    }
}
