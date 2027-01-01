import XCTest
@testable import Veloxity

final class StageTests:XCTestCase {
    private struct Samples:RandomNumberGenerator {
        var seed:UInt64 = 931
        mutating func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed }
        mutating func pick(_ n:Int) -> Int { Int(next() >> 32) % max(1,n) }
        mutating func number(_ n:Int) -> CGFloat { CGFloat(pick(n)) }
        mutating func cuts() -> [Double] { (0..<8).map { _ in Double(pick(130)) / 100 - 0.15 } }
    }

    private let plan = SeamPlan(room:CGRect(x:32,y:20,width:1000,height:700))
    private let small = CGSize(width:200,height:160)

    func testChoices() {
        let phone = SeamPlan(room:CGRect(x:0,y:0,width:420,height:800))
        XCTAssertEqual(StageLayout.suited(1,plan),.centre)
        XCTAssertEqual(StageLayout.suited(1,phone).frames([small],phone),[phone.room])
        XCTAssertEqual(StageLayout.suited(2,plan),.side); XCTAssertEqual(StageLayout.suited(2,phone),.stack)
        XCTAssertEqual(StageLayout.suited(3,plan),.main); XCTAssertEqual(StageLayout.suited(4,plan),.quarters)
        XCTAssertEqual(StageLayout.suited(5,plan),.cascade)
        for n in 1...9 {
            let list = StageLayout.choices(n,plan)
            XCTAssertEqual(list.first,.free); XCTAssertFalse(list.contains(.custom))
            XCTAssertTrue(list.contains(StageLayout.suited(n,plan)))
            for kind in list { XCTAssertGreaterThanOrEqual(kind.most ?? n,n) }
        }
    }

    func testLinesMoveBeforeWindowsShrink() {
        var least = [CGSize(width:670,height:160),small]
        let a = StageLayout.side.frames(least,plan,StageShares(x:[0.2],y:[]))
        XCTAssertEqual(a[0].width,670); XCTAssertEqual(a[1].width,324)
        least[1].width = 1340
        let b = StageLayout.side.frames(least,plan)
        XCTAssertEqual(b[0].width,331); XCTAssertEqual(b[1].width,663)
        let c = StageLayout.main.frames([small,small,small],plan)
        XCTAssertEqual(c[0].width,616); XCTAssertEqual(c[0].height,700)
        XCTAssertEqual(c[1].height,347); XCTAssertEqual(c[1].width,c[2].width)
        let d = StageLayout.side.frames([small,small,small,small],plan)
        XCTAssertEqual(d[1].minX - d[3].minX,52); XCTAssertEqual(d[3].minX - d[0].maxX,6)
        XCTAssertEqual(d[1].maxY,plan.room.maxY)
    }

    func testPeekingAndSteps() {
        let sizes = Array(repeating:small,count:7), frames = StageLayout.centre.frames(sizes,plan)
        XCTAssertEqual(frames[0].size,CGSize(width:720,height:602))
        for (i,r) in frames.enumerated() {
            let x = i.isMultiple(of:2) ? r.maxX - 44 : r.minX
            let head = CGRect(x:x,y:r.minY,width:44,height:SeamPlan.bar)
            XCTAssertFalse(frames.prefix(i).contains { head.intersects($0) })
        }
        let pile = StageLayout.cascade.frames(sizes,plan)
        for i in 1..<pile.count { XCTAssertEqual(pile[i - 1],pile[i].offsetBy(dx:26,dy:SeamPlan.bar)) }
        let more = sizes + [small]
        XCTAssertEqual(StageLayout.centre.frames(more,plan),StageLayout.cascade.frames(more,plan))
        let unit = CGRect(x:0.15,y:0.2,width:0.5,height:0.5)
        let one = StageLayout.custom.frames([small],plan,custom:[unit])
        XCTAssertEqual(one,[CGRect(x:182,y:160,width:500,height:350)])
        XCTAssertEqual(StageLink.units(one,plan.room),[unit])
    }

    func testWindowsComeBackInTheirOrder() {
        var book = StageBook(); let id = book.came("a#1","a",space:nil,into:nil,beside:false)
        book.came("b#1","b",space:nil,into:id,beside:false); book.came("c#1","c",space:nil,into:id,beside:false)
        let before = book.group(of:"a#1")?.windows ?? []
        XCTAssertEqual(before,["a#1","b#1","c#1"])
        for name in ["b#1","a#1","c#1"] { book.came(name,String(name.prefix(1)),space:nil,into:nil,beside:false); book.again(name,like:before) }
        XCTAssertEqual(book.group(of:"a#1")?.windows,before)
    }

    func testLinkedEdges() {
        let least = [small,small,small,CGSize(width:300,height:260)]
        let grid = StageLayout.quarters.frames(least,plan)
        let out = StageLink.pull(grid,0,.rightBottom,CGPoint(x:500,y:500),least:least,room:plan.room)
        XCTAssertEqual(out[3].size,least[3]); XCTAssertEqual(out[0].width,out[2].width)
        XCTAssertEqual(out[1].height,out[0].height); XCTAssertEqual(out[3].minY - out[1].maxY,6)
        XCTAssertEqual(StageLayout.quarters.frames(least,plan,StageLink.shares(.quarters,out,plan)),out)
        let back = StageLink.pull(out,3,.left,CGPoint(x:-700,y:0),least:least,room:plan.room)
        XCTAssertEqual(back[0].width,200); XCTAssertEqual(back[2].width,200)
        let loose = [grid[0],grid[1].offsetBy(dx:40,dy:0).insetBy(dx:40,dy:0)]
        let stopped = StageLink.pull(loose,0,.right,CGPoint(x:500,y:0),least:least,room:plan.room)
        XCTAssertEqual(stopped[1],loose[1]); XCTAssertEqual(stopped[1].minX - stopped[0].maxX,6)
        XCTAssertEqual(StageLink.pull([],1,.bottom,.zero,least:[],room:.zero),[])
    }

    private func checkTiles(_ frames:[CGRect],_ kind:StageLayout,_ plan:SeamPlan) {
        let count = min(kind.most ?? frames.count,frames.count)
        guard count > 1 else { return }
        let last = frames[(count - 1)...].reduce(CGRect.null) { $0.union($1) }
        let tiles = Array(frames.prefix(count - 1)) + [last]
        let gap = SeamPlan.gap
        // Adding half a gap around each place must cover the room once, except for the hinge.
        func area(_ r:CGRect) -> CGFloat { (r.width + gap) * (r.height + gap) }
        var expected = area(plan.room)
        if let fold = plan.fold { expected -= plan.stacks ? (fold.height - gap) * (plan.room.width + gap) : (fold.width - gap) * (plan.room.height + gap) }
        XCTAssertEqual(tiles.map(area).reduce(0,+),expected,"\(kind) \(tiles)")
        for (i,a) in tiles.enumerated() {
            for b in tiles.prefix(i) {
                XCTAssertGreaterThanOrEqual(max(a.minX - b.maxX,b.minX - a.maxX,a.minY - b.maxY,b.minY - a.maxY),gap,"\(kind) \(tiles)")
            }
        }
    }

    func testRooms() {
        var s = Samples()
        let sizes:[(CGFloat,CGFloat)] = [(420,800),(870,380),(1032,1300),(1376,960),(1000,660),(1000,660),(1000,660)]
        for pass in 0..<16 {
            for (i,size) in sizes.enumerated() {
                let room = CGRect(x:s.number(120) - 60,y:s.number(100),width:size.0 + (pass == 0 ? 0 : s.number(80)),height:size.1 + (pass == 0 ? 0 : s.number(80)))
                var p = SeamPlan(room:room)
                if i == 5 { p.fold = CGRect(x:room.minX + 385 + s.number(200),y:room.minY,width:14,height:room.height) }
                if i == 6 { p.fold = CGRect(x:room.minX,y:room.minY + 260 + s.number(135),width:room.width,height:12) }
                for n in 1...9 {
                    let cuts = StageShares(x:s.cuts(),y:s.cuts())
                    let units = (0..<n).map { _ in CGRect(x:s.number(110)/100,y:s.number(110)/100,width:s.number(100)/100,height:s.number(100)/100) }
                    for kind in StageLayout.allCases {
                        let tiled = kind.most != nil || kind == .main
                        // An even arrangement witnesses that these lower bounds fit, even for uneven new shares.
                        let even = kind.frames(Array(repeating:CGSize(width:1,height:1),count:n),p)
                        let least = even.map { r in
                            pass.isMultiple(of:2) ? CGSize(width:1 + s.number(Int(r.width)),height:1 + s.number(Int(r.height))) :
                                CGSize(width:80 + s.number(500),height:60 + s.number(360))
                        }
                        let out = kind.frames(least,p,cuts,custom:kind == .custom ? units : [])
                        XCTAssertEqual(out.count,n)
                        for (j,r) in out.enumerated() {
                            XCTAssertTrue([r.minX,r.minY,r.width,r.height].allSatisfy { $0.isFinite && $0.rounded() == $0 })
                            XCTAssertTrue(room.contains(r) && r.size.width >= 0 && r.size.height >= 0,"\(kind) \(r) \(room)")
                            if let fold = p.fold { XCTAssertFalse(r.intersects(fold)) }
                            if pass.isMultiple(of:2) {
                                XCTAssertTrue(r.width >= least[j].width && r.height >= least[j].height,"\(kind) \(p) \(out) \(least)")
                            }
                        }
                        if tiled { checkTiles(out,kind,p) }
                        let saved = StageLink.shares(kind,out,p)
                        let custom = kind == .custom ? StageLink.units(out,room) : []
                        XCTAssertEqual(kind.frames(least,p,saved,custom:custom),out,"\(kind) \(p)")
                    }
                }
            }
        }
    }

    func testReopenByName() throws {
        var book = StageBook()
        let a = book.came("one","editor",space:nil,into:nil,beside:false)
        let b = book.came("two","editor",space:nil,into:nil,beside:false)
        book.keep(a,true); book.keep(b,true); book.rename(b,"Draft")
        book.left("one"); book.left("two")
        XCTAssertEqual(book.shelf(nil).count,2)
        let saved = try JSONEncoder().encode(book)
        book = try JSONDecoder().decode(StageBook.self,from:saved)
        XCTAssertEqual(book.came("two","editor",space:nil,into:nil,beside:false),b)
        XCTAssertEqual(book.group(of:"two")?.name,"Draft")
        XCTAssertEqual(book.came("one","editor",space:nil,into:nil,beside:true),a)
        book.left("one"); book.came("one","editor",space:nil,into:b,beside:false)
        book.left("one")
        XCTAssertEqual(book.came("one","editor",space:nil,into:nil,beside:false),b)
        book.drop(b)
        XCTAssertNotEqual(book.group(of:"one")?.id,book.group(of:"two")?.id)
        XCTAssertEqual(book.current,book.group(of:"one")?.id)
    }

    func testGroupsAndSpaces() throws {
        var book = StageBook()
        let a = book.came("one","files",space:nil,into:nil,beside:false)
        XCTAssertEqual(book.came("two","archive",space:nil,into:nil,beside:true),a)
        book.arrange(a,.side)
        let b = book.came("three","files",space:nil,into:nil,beside:false)
        book.join("three",a)
        XCTAssertFalse(book.groups.contains { $0.id == b })
        XCTAssertEqual(book.group(of:"one")?.programs,["files","archive"])
        XCTAssertEqual(book.group(of:"one")?.layout,.main)
        book.raise("one"); XCTAssertEqual(book.group(of:"one")?.windows,["two","three","one"])
        let id = try XCTUnwrap(book.split("two"))
        XCTAssertEqual(book.groups.map(\.id),[a,id]); XCTAssertNil(book.split("two"))
        XCTAssertEqual(book.group(of:"two")?.programs,["archive"])
        book.merge(id,a); XCTAssertEqual(book.group(of:"two")?.windows,["three","one","two"])
        let home = UUID(), other = UUID()
        book.moved("two",space:home); book.gone(space:home,to:other)
        XCTAssertEqual(book.all(other).first?.windows,["two"])
        XCTAssertTrue(book.all(home).isEmpty)
        XCTAssertEqual(book.group(of:"one")?.programs,["files"])
    }

    func testPinnedAndNext() throws {
        var book = StageBook()
        let ids = (0..<6).map { book.came("w\($0)","p",space:nil,into:nil,beside:false) }
        book.pin(ids[0],true); book.pin(ids[2],true)
        book.select(ids[4]); book.select(ids[3])
        XCTAssertEqual(Array(book.shelf(nil).prefix(3).map(\.id)),[ids[0],ids[2],ids[4]])
        book.move(ids[2],to:99,space:nil); book.move(ids[1],to:-1,space:nil)
        XCTAssertEqual(Array(book.shelf(nil).prefix(3).map(\.id)),[ids[0],ids[2],ids[1]])
        let ring = book.all(nil).map(\.id)
        var seen = Set<UUID>()
        for _ in ids {
            let last = book.current, next = try XCTUnwrap(book.after(1,nil))
            book.select(next); seen.insert(next)
            XCTAssertEqual(book.after(-1,nil),last); XCTAssertEqual(book.all(nil).map(\.id),ring)
        }
        XCTAssertEqual(seen,Set(ids)); XCTAssertEqual(book.current,ids[3])
    }

    func testRepairAndOlderData() throws {
        let id = UUID()
        let data = Data("""
        {"future":42,"show":"sometimes","current":"\(UUID())","groups":[
        {"id":"\(id)","layout":"future","windows":["a","a","gone"],"shares":{"x":[0.37]}},
        {"id":"\(id)","windows":["a","b"],"programs":["p","p"]},{"kept":true,"programs":["read"]},{}]}
        """.utf8)
        var book = try JSONDecoder().decode(StageBook.self,from:data)
        XCTAssertEqual(book.show,.auto); XCTAssertEqual(book.groups.first?.layout,.free)
        XCTAssertEqual(book.groups.first?.shares,StageShares(x:[0.37],y:[]))
        XCTAssertNil(book.current)
        book.mend(open:[("a","p",nil),("b","p",nil),("new","read",nil),("b","p",nil)])
        XCTAssertEqual(Set(book.groups.map(\.id)).count,3)
        XCTAssertEqual(book.groups.flatMap(\.windows),["a","b","new"])
        XCTAssertEqual(book.group(of:"new")?.kept,true)
        XCTAssertEqual(book.group(of:"b")?.programs,["p"])
        XCTAssertEqual(try JSONDecoder().decode(StageBook.self,from:JSONEncoder().encode(book)),book)
    }

    func testPartners() {
        let roles:[String?] = ["terminal","web","settings","editor","reader","files","monitor","archive","preview","notes",nil]
        let out = StageBook.sorted(roles.enumerated().map { ("\($0.offset)",$0.element) })
        XCTAssertEqual(out.map(\.name),["Development","Research","System","Files",""])
        XCTAssertEqual(out.map(\.windows),[["0","3","8"],["1","4","9"],["2","6"],["5","7"],["10"]])
        let other = StageBook.sorted([("x","terminal"),("y","monitor"),("z","files"),("w","files")])
        XCTAssertEqual(other.map(\.name),["System","",""]); XCTAssertEqual(other.first?.windows,["x","y"])
    }

    func testBooks() throws {
        var s = Samples()
        let a = UUID(), b = UUID(), spaces:[UUID?] = [nil,a,b]
        for _ in 0..<50 {
            var book = StageBook(), open = Set<String>()
            for _ in 0..<200 {
                let space = spaces[s.pick(3)], list = book.groups
                let one = list.isEmpty ? StageGroup() : list[s.pick(list.count)]
                let id = one.id, other = list.isEmpty ? id : list[s.pick(list.count)].id
                let window = one.windows.isEmpty ? "missing" : one.windows[s.pick(one.windows.count)]
                let flag = s.pick(2) == 0
                switch list.isEmpty ? 0 : s.pick(20) {
                case 0...3:
                    let i = s.pick(24), name = "w\(i)"
                    book.came(name,"p\(i / 3)",space:space,into:s.pick(5) == 0 ? id : nil,beside:flag)
                    open.insert(name)
                case 4: book.left(window); open.remove(window)
                case 5: book.select(id)
                case 6: book.join(window,other)
                case 7: book.split(window)
                case 8: book.merge(id,other)
                case 9: book.raise(window)
                case 10: book.move(id,to:s.pick(14) - 2,space:one.space)
                case 11: book.rename(id,"Work")
                case 12: book.pin(id,flag)
                case 13: book.keep(id,flag)
                case 14: book.arrange(id,StageLayout.allCases[s.pick(StageLayout.allCases.count)])
                case 15: book.drop(id)
                case 16: book.moved(window,space:space)
                case 17: book.gone(space:flag ? a : b,to:flag ? b : a)
                case 18: book = try JSONDecoder().decode(StageBook.self,from:JSONEncoder().encode(book))
                default:
                    let live = open.sorted().map { ($0,"p\((Int($0.dropFirst()) ?? 0) / 3)",book.group(of:$0)?.space) }
                    book.mend(open:live)
                }
                let ids = book.groups.map(\.id), windows = book.groups.flatMap(\.windows)
                XCTAssertEqual(ids.count,Set(ids).count); XCTAssertEqual(Set(windows),open); XCTAssertEqual(windows.count,open.count)
                XCTAssertTrue(book.groups.allSatisfy { ($0.kept || !$0.windows.isEmpty) && Set($0.programs).count == $0.programs.count })
                if let current = book.current { XCTAssertTrue(ids.contains(current)) }
                for space in spaces {
                    let shelf = book.shelf(space), all = book.all(space)
                    XCTAssertEqual(Set(all.map(\.id)),Set(book.groups.filter { $0.space == space }.map(\.id)))
                    XCTAssertEqual(shelf,book.groups.filter { $0.space == space && $0.id != book.current })
                    XCTAssertFalse(shelf.drop { $0.pinned }.contains { $0.pinned })
                }
            }
        }
    }

    func testHingeAndTightCorners() {
        var book = plan
        book.fold = CGRect(x:355.5,y:20,width:11.5,height:700)
        let pair = StageLayout.side.frames([small,small],book)
        XCTAssertEqual(pair[0].maxX,355); XCTAssertEqual(pair[1].minX,367)
        let wide = CGSize(width:550,height:180)
        let centred = StageLayout.centre.frames([wide,small],book)
        XCTAssertTrue(centred.allSatisfy { pair[1].contains($0) })
        let saved = [CGRect(x:0,y:0,width:0.2,height:0.4)]
        let custom = StageLayout.custom.frames([wide],book,custom:saved)
        XCTAssertEqual(custom[0].width,550); XCTAssertTrue(pair[1].contains(custom[0]))
        book.fold = CGRect(x:32,y:380,width:1000,height:0)
        let rows = StageLayout.thirds.frames([small,small,small],book)
        XCTAssertTrue(rows.allSatisfy { $0.minY >= 380 || $0.maxY <= 380 })
        let sizes = [small,small,small,small]
        let full = StageLayout.side.frames(sizes,plan,StageShares(x:[0.98],y:[]))
        XCTAssertEqual(full[1].width,200); XCTAssertEqual(full[1].minX - full[3].minX,52)
        let tiny = SeamPlan(room:CGRect(x:2.5,y:7.5,width:7,height:9))
        for kind in StageLayout.allCases {
            XCTAssertTrue(kind.frames([],tiny).isEmpty)
            let out = kind.frames(sizes,tiny,StageShares(x:[.nan],y:[.infinity]))
            XCTAssertTrue(out.allSatisfy { $0.size.width >= 0 && $0.size.height >= 0 && $0.minX >= tiny.room.minX &&
                $0.minY >= tiny.room.minY && $0.maxX <= tiny.room.maxX && $0.maxY <= tiny.room.maxY })
        }
    }

    func testRememberDrags() {
        var s = Samples()
        for kind:StageLayout in [.side,.stack,.thirds,.quarters,.main] {
            for n in 2...(kind.most ?? 6) {
                let least = (0..<n).map { _ in CGSize(width:90 + s.number(110),height:55 + s.number(70)) }
                var out = kind.frames(least,plan)
                for _ in 0..<40 {
                    let i = s.pick(n), r = out[i]
                    let right = r.maxX < plan.room.maxX, left = r.minX > plan.room.minX
                    let bottom = r.maxY < plan.room.maxY
                    if !right && !left && !bottom { continue }
                    let edge:SeamPlan.Edge = right ? (bottom ? .rightBottom : .right) : left ? (bottom ? .leftBottom : .left) : .bottom
                    let delta = CGPoint(x:s.number(700) - 350,y:s.number(700) - 350)
                    out = StageLink.pull(out,i,edge,delta,least:least,room:plan.room)
                    checkTiles(out,kind,plan)
                    XCTAssertEqual(kind.frames(least,plan,StageLink.shares(kind,out,plan)),out)
                }
            }
        }
    }

    func testChoicesAtTheFold() {
        var p = plan
        for fold in [CGRect(x:520,y:20,width:18,height:700),CGRect(x:32,y:330,width:1000,height:15)] {
            p.fold = fold
            for n in 1...9 {
                var seen = [[CGRect]]()
                for kind in StageLayout.choices(n,p) {
                    let frames = kind.frames(Array(repeating:small,count:n),p)
                    XCTAssertFalse(seen.contains(frames)); seen.append(frames)
                    if kind != .free { XCTAssertTrue(frames.allSatisfy { $0.width >= small.width && $0.height >= small.height }) }
                }
            }
        }
    }
}
