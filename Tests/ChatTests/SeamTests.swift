import XCTest
@testable import Veloxity

/// The windows of programs apart from any desktop: where they lie, what arrives of them, and which program they belong to.
final class SeamTests:XCTestCase {
    private let phone = SeamPlan(whole:CGRect(x:0,y:0,width:393,height:760),room:CGRect(x:0,y:0,width:393,height:700)), pad = SeamPlan(whole:CGRect(x:0,y:0,width:1000,height:700),room:CGRect(x:0,y:0,width:1000,height:640))

    func testHalvesShareTheRoom() {
        for plan in [phone,pad] {
            let two = plan.halves.map(plan.frame)
            XCTAssertFalse(two[0].intersects(two[1]))
            XCTAssertEqual(two[0].union(two[1]),plan.room)
        }
        XCTAssertEqual(phone.halves,[.top,.bottom]); XCTAssertEqual(pad.halves,[.left,.right])
        XCTAssertEqual(phone.turned(.left),.top); XCTAssertEqual(pad.turned(.bottom),.right)
    }
    func testAWindowNeverGetsLost() {
        for at in [CGPoint(x:-5000,y:-5000),CGPoint(x:5000,y:5000)] {
            let kept = pad.keep(CGRect(origin:at,size:CGSize(width:400,height:300)))
            XCTAssertGreaterThanOrEqual(kept.intersection(pad.room).width,88); XCTAssertGreaterThanOrEqual(kept.minY,0); XCTAssertLessThanOrEqual(kept.minY,pad.room.maxY - SeamPlan.bar)
        }
    }
    func testLetGoAtAnEdge() {
        XCTAssertEqual(pad.snap(CGPoint(x:4,y:300)),.left); XCTAssertEqual(pad.snap(CGPoint(x:996,y:300)),.right); XCTAssertEqual(pad.snap(CGPoint(x:500,y:3)),.large); XCTAssertNil(pad.snap(CGPoint(x:500,y:300)))
        XCTAssertEqual(phone.snap(CGPoint(x:200,y:3)),.large); XCTAssertEqual(phone.snap(CGPoint(x:200,y:695)),.bottom)
    }
    func testAProgramThatNeedsMoreIsShownSmaller() {
        let fits = SeamPlan.fill(CGSize(width:393,height:600),least:CGSize(width:600,height:300),each:2)
        XCTAssertEqual(fits.size,CGSize(width:786,height:1200)); XCTAssertEqual(fits.each,2)
        let wide = SeamPlan.fill(CGSize(width:393,height:600),least:CGSize(width:1179,height:300),each:2)
        XCTAssertEqual(wide.size.width,1179); XCTAssertEqual(wide.each,3,accuracy:0.001); XCTAssertEqual(wide.size.height,1800,accuracy:1)
    }
    func testQuartersFillTheRoom() {
        var plan = SeamPlan(); plan.whole = CGRect(x:0,y:0,width:1200,height:800); plan.room = plan.whole
        let four = plan.places(.four).map(plan.frame)
        XCTAssertEqual(four.count,4)
        for (at,one) in four.enumerated() { XCTAssertTrue(plan.room.contains(one)); for other in four[(at + 1)...] { XCTAssertFalse(one.intersects(other)) } }
        XCTAssertEqual(plan.places(.three).count,3)
    }
    func testAllWindowsFitBesideEachOther() {
        let room = CGRect(x:0,y:128,width:900,height:560)
        for count in 1...9 {
            let frames = (0..<count).map { CGRect(x:CGFloat($0 * 37 % 300),y:CGFloat($0 * 61 % 200),width:420 + CGFloat($0 * 30),height:340) }, out = SeamPlan.spread(frames,in:room)
            for (at,one) in out.enumerated() {
                XCTAssertTrue(room.insetBy(dx:-1,dy:-1).contains(one),"\(count): \(one)")
                XCTAssertEqual(one.width / one.height,frames[at].width / frames[at].height,accuracy:0.01)
                for other in out[(at + 1)...] { XCTAssertFalse(one.insetBy(dx:1,dy:1).intersects(other)) }
            }
        }
    }
    func testAScaleIsWhatItSays() {
        // 100 % is one pixel of the program for one point, whatever the computer itself enlarges.
        for percent in SeamScale.steps { XCTAssertEqual(SeamScale.each(percent,whole:SeamScale.whole(percent)) * CGFloat(percent) / 100,CGFloat(SeamScale.whole(percent)),accuracy:0.001) }
        let store = UserDefaults(suiteName:"seam.scale.test")!; store.removePersistentDomain(forName:"seam.scale.test")
        let id = UUID(); SeamScale(percent:125).save(id,nil,store); SeamScale(percent:175).save(id,"gimp",store)
        XCTAssertEqual(SeamScale.load(id,nil,store).percent,125); XCTAssertEqual(SeamScale.load(id,"gimp",store).percent,175); XCTAssertNil(SeamScale.load(UUID(),nil,store).percent)
    }
    func testAPlaceFitsAnotherRoom() {
        let a = CGRect(x:0,y:0,width:1000,height:800), b = CGRect(x:0,y:0,width:500,height:400)
        guard case .free(let one) = SeamPlace(.free(CGRect(x:100,y:80,width:400,height:300)),a).spot(b) else { return XCTFail() }
        XCTAssertEqual(one,CGRect(x:50,y:40,width:200,height:150))
        for spot in [SeamPlan.Spot.large,.full,.left,.topRight,.bottomLeft] { XCTAssertEqual(SeamPlace(spot,a).spot(b),spot) }
    }
    func testDesktopsComeAndGo() {
        let store = UserDefaults(suiteName:"seam.spaces.test")!; store.removePersistentDomain(forName:"seam.spaces.test")
        var spaces = SeamSpaces(); let first = spaces.now.id, second = spaces.add().id
        spaces.current = 1; spaces.homes["gimp"] = second; spaces.move(1,0)
        XCTAssertEqual(spaces.now.id,second); XCTAssertEqual(spaces.current,0)
        spaces.copy(0); XCTAssertEqual(spaces.all.count,3); XCTAssertEqual(spaces.now.id,second)
        XCTAssertNotNil(spaces.remove(0)); XCTAssertNotEqual(spaces.homes["gimp"],second); XCTAssertTrue(spaces.all.contains { $0.id == spaces.homes["gimp"] })
        _ = spaces.remove(0); XCTAssertEqual(spaces.all.map(\.id),[first]); XCTAssertNil(spaces.remove(0))
        let id = UUID(); spaces.save(id,store); XCTAssertEqual(SeamSpaces.load(id,store),spaces)
    }
    func testOnlyWhatCanBeSeenIsDrawn() {
        let low = CGRect(x:0,y:0,width:100,height:100)
        XCTAssertEqual(SeamPlan.seen([low,low]),[false,true])
        XCTAssertEqual(SeamPlan.seen([low,CGRect(x:0,y:0,width:50,height:100),CGRect(x:50,y:0,width:50,height:100)]),[false,true,true])
        XCTAssertEqual(SeamPlan.seen([low,CGRect(x:0,y:0,width:99,height:100)]),[true,true])
    }
    func testStretchKeepsTheLeastSize() {
        let frame = CGRect(x:100,y:100,width:400,height:300)
        XCTAssertEqual(pad.stretch(frame,.left,CGPoint(x:900,y:0),least:.zero).maxX,500)
        XCTAssertEqual(pad.stretch(frame,.rightBottom,CGPoint(x:-900,y:-900),least:CGSize(width:250,height:180)).size,CGSize(width:250,height:180 + SeamPlan.bar))
    }

    // MARK: What arrives

    private final class Base:ComputerScreen,@unchecked Sendable {
        let news = ScreenNews()
        func look<T>(_ body:(UnsafeRawPointer,Int,Int,Int)->T) -> T? { nil }
        func point(_ at:CGPoint,_ buttons:ScreenButtons) {}
        func wheel(_ at:CGPoint,across:Int,down:Int) {}
        func key(_ key:ScreenKey,down:Bool) {}
        func letter(_ letter:Character) {}
        func copy(_ text:String) {}
        func resize(width:Int,height:Int) -> Bool { true }
        func pace(_ milliseconds:Int) {}
    }
    private final class Told:@unchecked Sendable { private let line = NSLock(); private var all:[DotValue] = []; func add(_ one:DotValue) { line.withLock { all.append(one) } }; var list:[DotValue] { line.withLock { all } } }
    private func words(_ text:String) -> Data { let body = Data(text.utf8); var out = withUnsafeBytes(of:UInt32(body.count + 1).littleEndian) { Data($0) }; out.append(0x4A); return out + body }
    private func pixels(_ id:UInt32,_ x:UInt16,_ y:UInt16,_ w:UInt16,_ h:UInt16,_ value:UInt8) -> Data {
        var body = withUnsafeBytes(of:id.littleEndian) { Data($0) }
        for one in [x,y,w,h] { body += withUnsafeBytes(of:one.littleEndian) { Data($0) } }
        body.append(1); body += Data(repeating:value,count:Int(w) * Int(h) * 4)
        return withUnsafeBytes(of:UInt32(body.count + 1).littleEndian) { Data($0) } + [0x50] + body
    }
    func testWindowsArePutTogetherAsTheyLie() {
        let told = Told(), screen = SeamScreen(Base(),tell:{ told.add($0) },size:{ _,_ in },leave:{})
        let pipe = Pipe()
        let data = words(#"{"t":"size","w":40,"h":30}"#) + words(#"{"t":"win","id":7,"x":2,"y":3,"w":10,"h":10,"pop":false,"title":"A","class":"Mousepad"}"#) + words(#"{"t":"win","id":9,"x":6,"y":6,"w":4,"h":4,"pop":true}"#)
            + pixels(7,0,0,10,10,0x55) + pixels(9,0,0,4,4,0xAA) + pixels(7,0,0,99,99,0x11) + words(#"{"t":"active","id":7}"#)
        pipe.fileHandleForWriting.write(data); try? pipe.fileHandleForWriting.close()
        SeamReader.run(dup(pipe.fileHandleForReading.fileDescriptor)) { screen }
        XCTAssertEqual(screen.size,CGSize(width:40,height:30)); XCTAssertEqual(screen.windows.map(\.id),[9,7])
        let seen = screen.look { bytes,_,_,stride in [(0,0),(2,3),(7,7),(11,12),(12,13)].map { bytes.load(fromByteOffset:$0.1 * stride + $0.0 * 4,as:UInt8.self) } }
        XCTAssertEqual(seen,[0x18,0x55,0xAA,0x55,0x18])
        let eye = UUID(); screen.see(eye,[7]); screen.see(eye,[7]); screen.place(7,CGRect(x:1,y:2,width:3,height:4))
        XCTAssertEqual(told.list.filter { $0["do"].string == "see" }.count,1); XCTAssertEqual(told.list.last?["w"].int,3)
        screen.heard(["t":"gone","id":9]); XCTAssertNil(screen.picture(9))
    }
    func testWhatStayedTheSameIsNotDrawn() {
        let picture = SeamPicture(8,8), old = [UInt8](repeating:0,count:256)
        XCTAssertTrue(old.withUnsafeBytes { picture.take($0.baseAddress!,x:0,y:0,width:8,height:8) }.isNull)
        var new = old; new[8 * 4 * 3 + 4] = 9
        XCTAssertEqual(new.withUnsafeBytes { picture.take($0.baseAddress!,x:0,y:0,width:8,height:8) },CGRect(x:1,y:3,width:1,height:1))
        XCTAssertTrue(new.withUnsafeBytes { picture.take($0.baseAddress!,x:4,y:0,width:8,height:8) }.isNull)
    }

    // MARK: Programs

    private func program(_ id:String,_ name:String,_ more:[String:DotValue] = [:]) -> SeamProgram { SeamProgram(.object(more.merging(["id":.text(id),"name":.text(name)]) { $1 }))! }
    func testProgramsAreFoundAndKnownByTheirWindows() {
        let all = [program("org.xfce.mousepad","文字編輯器",["kind":"Text Editor","groups":.list(["Utility","TextEditor"])]),program("pcmanfm","檔案管理程式",["groups":.list(["System","FileManager"])]),program("dot-terminal","終端機",["class":"XTerm"])]
        XCTAssertEqual(SeamProgram.search(all,"編輯").map(\.id),["org.xfce.mousepad"]); XCTAssertEqual(SeamProgram.search(all,"text ed").map(\.id),["org.xfce.mousepad"]); XCTAssertTrue(SeamProgram.search(all,"xyz").isEmpty)
        XCTAssertEqual(all.map(\.group),[.office,.files,.other])
        var info = SeamInfo(id:1); info.program = "Mousepad"; XCTAssertEqual(SeamProgram.of(info,in:all)?.id,"org.xfce.mousepad"); info.program = "XTerm"; XCTAssertEqual(SeamProgram.of(info,in:all)?.id,"dot-terminal"); info.program = "Gimp"; XCTAssertNil(SeamProgram.of(info,in:all))
    }
    func testTheShelfRemembers() {
        let all = [program("pcmanfm","Files"),program("dot-terminal","Terminal"),program("x","X")], store = UserDefaults(suiteName:"seam.tests")!, id = UUID()
        defer { store.removePersistentDomain(forName:"seam.tests") }
        var shelf = SeamShelf.load(id,store); XCTAssertEqual(shelf.row(all).map(\.id),["pcmanfm","dot-terminal"])
        shelf.pin("x",true,all); shelf.pin("pcmanfm",false,all); shelf.opened("x"); shelf.opened("dot-terminal"); shelf.opened("x"); shelf.love("x",true); shelf.save(id,store)
        let again = SeamShelf.load(id,store); XCTAssertEqual(again.row(all).map(\.id),["dot-terminal","x"]); XCTAssertEqual(again.recent,["x","dot-terminal"]); XCTAssertEqual(again.loved,["x"])
    }

    // MARK: Words in the making

    @MainActor func testAWordIsOnlyWrittenWhenItIsDone() {
        final class Pad:ComputerScreen,@unchecked Sendable {
            let news = ScreenNews(); var text = ""
            func look<T>(_ body:(UnsafeRawPointer,Int,Int,Int)->T) -> T? { nil }
            func point(_ at:CGPoint,_ buttons:ScreenButtons) {}
            func wheel(_ at:CGPoint,across:Int,down:Int) {}
            func key(_ key:ScreenKey,down:Bool) { if down { text += "<key>" } }
            func letter(_ letter:Character) { text.append(letter) }
            func copy(_ text:String) {}
            func resize(width:Int,height:Int) -> Bool { true }
            func pace(_ milliseconds:Int) {}
        }
        let hands = ScreenHands(), pad = Pad(); var shown:[String] = []
        hands.target = .screen(pad); hands.composing = { text,_ in shown.append(text) }
        hands.setMarkedText("ㄓㄨ",selectedRange:NSRange(location:2,length:0)); XCTAssertEqual(pad.text,""); XCTAssertNotNil(hands.markedTextRange)
        hands.deleteBackward(); XCTAssertEqual(hands.marked,"ㄓ"); XCTAssertEqual(pad.text,"")
        hands.setMarkedText("中文",selectedRange:NSRange(location:2,length:0)); hands.insertText("中文"); XCTAssertEqual(pad.text,"中文"); XCTAssertNil(hands.markedTextRange)
        hands.setMarkedText("字",selectedRange:NSRange(location:1,length:0)); hands.unmarkText(); XCTAssertEqual(pad.text,"中文字"); XCTAssertEqual(shown.last,"")
    }

    // MARK: Windows (RemoteApp), as its orders describe windows

    private func info(_ style:UInt32,_ extended:UInt32 = 0,owner:UInt32 = 0,state:UInt32 = 5) -> SeamInfo {
        var one = SeamInfo(id:7); one.read(.object(SeamDesk.words(7,owner,CGRect(x:10,y:20,width:300,height:200),"Notes",style:style,extended:extended,state:state))); return one
    }
    func testWindowsSaysWhatAWindowIs() {
        let main = info(0x14CF_0000)
        XCTAssertFalse(main.pops); XCTAssertFalse(main.dialog); XCTAssertFalse(main.fixed); XCTAssertEqual(main.title,"Notes"); XCTAssertEqual(main.frame,CGRect(x:10,y:20,width:300,height:200))
        XCTAssertTrue(info(0x9400_0000,0x88).pops,"a menu"); XCTAssertTrue(info(0x9400_0000,0x88 | 0x20).hint,"a hint lets touches through")
        let dialog = info(0x94C8_0000,owner:3); XCTAssertTrue(dialog.dialog); XCTAssertTrue(dialog.fixed); XCTAssertFalse(dialog.pops); XCTAssertEqual(dialog.over,3)
        XCTAssertTrue(info(0x15CF_0000,state:3).large)
    }
    func testAWindowNobodySeesIsNotCopied() {
        let desk = SeamDesk(), screen = SeamScreen(DeskScreen(seam:desk,trusts:{ _,_,_ in false }),tell:{ desk.tell($0) },size:{ _,_ in },leave:{})
        desk.screen = screen
        let title = strdup("Notes")!; defer { free(title) }
        desk.window(VXDeskWindow(id:7,owner:0,x:0,y:0,width:4,height:2,title:title,style:0x14CF_0000,extended:0,state:5)); desk.program(7,"notepad.exe")
        XCTAssertEqual(screen.windows.first?.program,"notepad.exe"); XCTAssertEqual(SeamProgram.of(screen.windows[0],in:SeamProgram.windows(SeamShelf()))?.id,"notepad.exe")
        // Rows of a larger picture lie further apart than the part is wide.
        var pixels = [UInt32](repeating:0,count:16); pixels[1] = 0xFF11_2233; pixels[9] = 0xFF44_5566
        pixels.withUnsafeBytes { desk.drew(7,0,0,4,2,$0.baseAddress!,32) }
        XCTAssertEqual(screen.picture(7)?.read { ($0.load(fromByteOffset:4,as:UInt32.self),$0.load(fromByteOffset:20,as:UInt32.self)) }.1,0xFF44_5566)
        screen.see(UUID(),[]); pixels[1] = 0; pixels.withUnsafeBytes { desk.drew(7,0,0,4,2,$0.baseAddress!,32) }
        XCTAssertEqual(screen.picture(7)?.read { $0.load(fromByteOffset:4,as:UInt32.self) },0xFF11_2233)
        desk.window(VXDeskWindow(id:7,owner:0,x:0,y:0,width:4,height:2,title:title,style:0x34CF_0000,extended:0,state:2)); XCTAssertTrue(screen.windows[0].hidden)
        desk.gone(7); XCTAssertTrue(screen.windows.isEmpty)
    }
    /// Two windows of the system show the same computer. Each hears only of what is its own, and one that closes leaves the rest.
    func testTwoRoomsShareOneComputer() {
        final class Heard:@unchecked Sendable { private let lock = NSLock(); private var ids:[String] = []; func add(_ one:String) { lock.withLock { ids.append(one) } }; func take() -> [String] { lock.withLock { defer { ids = [] }; return ids } } }
        let told = Told(), screen = SeamScreen(Base(),tell:{ told.add($0) },size:{ _,_ in },leave:{}), first = UUID(), second = UUID(), one = Heard(), two = Heard()
        func note(_ to:Heard) -> @Sendable (SeamScreen.Event)->Void { { event in switch event { case .window(let info): to.add("+\(info.id)"); case .gone(let id): to.add("-\(id)"); default: break } } }
        screen.hear(first,note(one)); screen.heard(["t":"win","id":7,"w":10,"h":10]); XCTAssertEqual(one.take(),["+7"])
        screen.hear(second,note(two)); XCTAssertEqual(two.take(),[])
        screen.give(7,to:second); XCTAssertEqual(one.take(),["-7"]); XCTAssertEqual(two.take(),["+7"])
        screen.heard(["t":"win","id":9,"w":10,"h":10]); XCTAssertEqual(one.take(),["+9"]); XCTAssertEqual(two.take(),[])
        // Side by side on the computer, so that nothing is pressed through another window.
        XCTAssertEqual(screen.room(first,CGSize(width:400,height:300)).shift,0); XCTAssertEqual(screen.room(second,CGSize(width:200,height:500)).shift,400)
        XCTAssertEqual(screen.room(first,CGSize(width:400,height:300)).whole,CGSize(width:600,height:500))
        screen.hear(second,nil); XCTAssertEqual(one.take(),["+7"])
    }
    func testNothingLiesAcrossTheFold() {
        var plan = SeamPlan(); plan.whole = CGRect(x:0,y:0,width:900,height:640); plan.room = plan.whole; plan.fold = CGRect(x:440,y:0,width:20,height:640)
        XCTAssertFalse(plan.stacks)
        let across = plan.clear(CGRect(x:200,y:40,width:500,height:400)); XCTAssertFalse(across.intersects(plan.fold!),"\(across)"); XCTAssertTrue(plan.whole.contains(across))
        XCTAssertEqual(plan.clear(CGRect(x:20,y:20,width:300,height:300)),CGRect(x:20,y:20,width:300,height:300))
        let next = plan.clear(CGRect(x:200,y:40,width:500,height:400),[across]); XCTAssertFalse(next.intersects(across),"\(next)")
        for spot in plan.halves { let frame = plan.frame(spot); XCTAssertFalse(frame.intersects(plan.fold!.insetBy(dx:1,dy:0)),"\(frame)") }
        plan.fold = CGRect(x:0,y:310,width:900,height:20); XCTAssertTrue(plan.stacks)
        for spot in plan.halves { let frame = plan.frame(spot); XCTAssertFalse(frame.intersects(plan.fold!.insetBy(dx:0,dy:1)),"\(frame)") }
    }
    func testAProgramOfItsOwnGetsNothingElse() {
        final class Heard:@unchecked Sendable { private let lock = NSLock(); private var ids:[String] = []; func add(_ one:String) { lock.withLock { ids.append(one) } }; func take() -> [String] { lock.withLock { defer { ids = [] }; return ids } } }
        func note(_ to:Heard) -> @Sendable (SeamScreen.Event)->Void { { event in switch event { case .window(let info): to.add("+\(info.id)"); case .gone(let id): to.add("-\(id)"); default: break } } }
        let screen = SeamScreen(Base(),tell:{ _ in },size:{ _,_ in },leave:{}), app = UUID(), alone = UUID(), later = UUID(), one = Heard(), two = Heard(), three = Heard()
        screen.hear(app,note(one)); screen.heard(["t":"win","id":7,"w":10,"h":10]); screen.heard(["t":"win","id":8,"w":10,"h":10]); _ = one.take()
        screen.hear(alone,alone:true,note(two)); screen.give(7,to:alone); XCTAssertEqual(two.take(),["+7"])
        // The app goes to the background. Its other window waits, and news of it goes nowhere.
        screen.hear(app,nil); screen.heard(["t":"win","id":8,"w":20,"h":10]); XCTAssertEqual(two.take(),[])
        screen.hear(later,note(three)); XCTAssertEqual(three.take(),["+8"])
        screen.hear(alone,nil); XCTAssertEqual(three.take(),["+7"])
    }
    func testAWindowComesBackToItsPlace() {
        let large = CGRect(x:0,y:0,width:950,height:1150), small = CGRect(x:0,y:0,width:490,height:560), frame = CGRect(x:155,y:340,width:590,height:480)
        let there = SeamPlan.carry(frame,large,small)
        XCTAssertTrue(small.contains(there),"\(there)"); XCTAssertEqual(SeamPlan.carry(frame,large,large),frame)
        // One that was pushed over the edge on purpose stays there.
        XCTAssertLessThan(SeamPlan.carry(CGRect(x:-100,y:0,width:300,height:200),large,small).minX,0)
    }
    func testSecretsAreNotKept() {
        for one in ["482913","sk-abc123","Tr0ub4dor&3x"] { XCTAssertTrue(ClipShelf.secret(one),one) }
        for one in ["npm install","https://example.com/A1b","hello","ls -la /home"] { XCTAssertFalse(ClipShelf.secret(one),one) }
        XCTAssertEqual(ComputerPanel.free("a.txt",["a.txt","a 2.txt"]),"a 3.txt"); XCTAssertEqual(ComputerPanel.free("b",["a"]),"b")
    }
    @MainActor func testWhatIsShownIsWrittenDownByName() {
        let tree = DotValue.object(["parts":.list([.object(["role":.text("application"),"name":.text("Mousepad")]),
            .object(["role":.text("frame"),"name":.text("Untitled"),"frame":.list([.number(0),.number(0),.number(400),.number(300)])]),
            .object(["role":.text("push button"),"name":.text("Save"),"frame":.list([.number(10),.number(10),.number(60),.number(30)])]),
            .object(["role":.text("check menu item"),"name":.text("Show Hidden"),"frame":.list([.number(5),.number(100),.number(290),.number(27)])]),
            .object(["role":.text("push button"),"name":.text("Next"),"frame":.list([.number(10),.number(100),.number(30),.number(30)])]),
            .object(["role":.text("password text"),"name":.text("Password"),"frame":.list([.number(10),.number(60),.number(200),.number(30)]),"is":.list([.text("focused")])])])])
        let parts = ComputerTeach.read(tree)
        XCTAssertEqual(ComputerTeach.under(CGPoint(x:20,y:20),parts)?.name,"Save"); XCTAssertEqual(ComputerTeach.under(CGPoint(x:20,y:110),parts)?.name,"Show Hidden"); XCTAssertEqual(parts.first?.app,"Mousepad"); XCTAssertNil(ComputerTeach.under(CGPoint(x:300,y:200),parts))
        XCTAssertTrue(ComputerTeach.hides(parts.first { $0.focused }))
        let body = ComputerTeach.body(name:"Save a note",use:"When a note\nhas to be kept",steps:["Click “Save”","  "],notes:"",computer:"Test")
        XCTAssertEqual(SkillRouter.field("name",in:body),"Save a note"); XCTAssertEqual(SkillRouter.field("description",in:body),"When a note has to be kept"); XCTAssertTrue(body.contains("1. Click “Save”")); XCTAssertFalse(body.contains("2. "))
    }
    func testAFewLettersAreEnough() {
        XCTAssertNil(PaletteMatch.score("xyz","Terminal")); XCTAssertNotNil(PaletteMatch.score("tml","Terminal"))
        XCTAssertGreaterThan(PaletteMatch.score("te","Terminal")!,PaletteMatch.score("te","Notes")!)
        XCTAssertGreaterThan(PaletteMatch.score("ah","Left half and High")!,0); XCTAssertNotNil(PaletteMatch.score("uber","Über mich")); XCTAssertNotNil(PaletteMatch.score("視窗","所有視窗"))
        XCTAssertGreaterThan(PaletteMatch.score("nd","Next desktop")!,PaletteMatch.score("nd","Windows")!)
    }
    func testWindowsProgramsByName() {
        XCTAssertEqual(SeamProgram.windows("||WordViewer").name,"WordViewer"); XCTAssertEqual(SeamProgram.windows("C:\\Tools\\editor.exe").name,"Editor")
        var shelf = SeamShelf(); shelf.opened("calc.exe"); XCTAssertTrue(SeamProgram.windows(shelf).contains { $0.id == "calc.exe" })
    }
}
