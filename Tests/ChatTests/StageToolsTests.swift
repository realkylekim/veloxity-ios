import XCTest
@testable import Veloxity

final class StageToolsTests:XCTestCase {
    private func view(_ title:String,_ windows:[UInt32] = [],dot:String? = nil,current:Bool = false) -> StageView {
        StageView(id:UUID(),title:title,current:current,kept:false,pinned:false,layout:"free",
                  windows:windows.map { .init(number:$0,title:"Note",program:"Editor") },dot:dot)
    }

    func testReadAndOrders() throws {
        let one = view("Notes"), two = view("Code")
        func order(_ args:[String:Any]) throws -> StageOrder? { try StageTools.parse(.init(args),[one,two]) }
        XCTAssertNil(try order([:]))
        XCTAssertNil(try order(["action":"list"]))
        XCTAssertEqual(try order(["action":"turn_on"]),.turnOn)
        XCTAssertEqual(try order(["action":"turn_off"]),.turnOff)
        XCTAssertEqual(try order(["action":"make","windows":["9","10","9"],"name":"Work"]),.make(windows:[9,10],name:"Work"))
        XCTAssertEqual(try order(["action":"own","windows":[10,9]]),.own(windows:[10,9],name:""))
        XCTAssertEqual(try order(["action":"add","window":10,"workspace":2]),.add(10,to:two.id))
        XCTAssertEqual(try order(["action":"take","window":"4294967295"]),.take(.max))
        XCTAssertEqual(try order(["action":"name","workspace":" notes ","name":"New"]),.name(one.id,"New"))
        XCTAssertEqual(try order(["action":"pin","workspace":two.id.uuidString.lowercased(),"on":false]),.pin(two.id,false))
        XCTAssertEqual(try order(["action":"keep","workspace":"1"]),.keep(one.id,true))
        XCTAssertEqual(try order(["action":"layout","workspace":"Code","layout":"centre"]),.layout(two.id,"centre"))
        XCTAssertEqual(try order(["action":"show","workspace":"Notes"]),.show(one.id))
        XCTAssertEqual(try order(["action":"sort"]),.sort)
    }

    func testErrorsGiveChoices() {
        let one = view("Notes"), two = view("Code")
        func error(_ args:[String:Any],_ views:[StageView],_ words:[String]) {
            XCTAssertThrowsError(try StageTools.parse(.init(args),views)) { error in
                for word in words { XCTAssertTrue((error as? AgentProblem)?.text.contains(word) == true,"Missing \(word) in \(error)") }
            }
        }
        error(["action":"layout","workspace":"1","layout":"wide"],[one],["free","side","stack","thirds","quarters","main","centre","cascade","custom"])
        error(["action":"show","workspace":"3"],[one,two],["1","Notes","2","Code"])
        error(["action":"show","workspace":"notes"],[one,view("NOTES")],["Several",one.id.uuidString])
        error(["action":"pin","workspace":"1"],[],["no workspaces"])
        error(["action":"select"],[one],["show","list"])
    }

    func testBadWindowNeverMeansAllWindows() {
        for bad:Any in [0,-1,1.5,4294967296,true,NSNull(),"",["1","bad"],[Int]()] {
            XCTAssertThrowsError(try StageTools.parse(.init(["action":"own","windows":bad]),[]))
        }
        XCTAssertThrowsError(try StageTools.parse(.init(["action":"make"]),[]))
        XCTAssertThrowsError(try StageTools.parse(.init(["action":"pin","workspace":"1","on":"maybe"]),[view("One")]))
    }

    func testOnlyListLooks() {
        XCTAssertEqual(StageTools.effect(.init([:])),.looks)
        XCTAssertEqual(StageTools.effect(.init(["action":"list"])),.looks)
        for action in ["turn_on","turn_off","make","own","take","add","layout","name","show","pin","keep","sort","unknown"] {
            XCTAssertEqual(StageTools.effect(.init(["action":action])),.changes)
        }
    }

    func testPersonChooses() {
        XCTAssertThrowsError(try StageTools.parse(.init(["action":"show","workspace":1]),[view("One")],person:true)) {
            XCTAssertTrue(($0 as? AgentProblem)?.text.contains("person chooses what they look at") == true)
        }
    }

    func testOnlyPartsMayRunBesideThePerson() {
        for tool in ["window_read","window_use"] {
            XCTAssertTrue(StageAccess.beside(tool,person:true,on:true))
            XCTAssertFalse(StageAccess.beside(tool,person:false,on:true))
            XCTAssertFalse(StageAccess.beside(tool,person:true,on:false))
        }
        for tool in ["computer_click","computer_drag","computer_type","computer_key_press","computer_scroll","window_arrange","computer_observe","other"] {
            XCTAssertFalse(StageAccess.beside(tool,person:true,on:true))
        }
    }

    func testOwnerMustStillMatchAndWindowMustBeAside() {
        let views = [view("Main",[1],dot:"A",current:true),view("Mine",[0,2,3,4,5],dot:"A"),
                     view("Other",[5,6],dot:"B"),view("Unclaimed",[7])]
        let allowed = StageAccess.windows(views,agent:"A") { id in id == 3 ? nil : id == 4 ? "a" : "A" }
        XCTAssertEqual(allowed,[2])
        XCTAssertTrue(StageAccess.windows(views,agent:"A") { _ in nil }.isEmpty)
    }

    @MainActor func testNewestLivingDesk() {
        let id = UUID(), first = TestDesk()
        StageDesks.register(id,first)
        defer { StageDesks.leave(id,first) }
        var next:TestDesk? = TestDesk()
        StageDesks.register(id,next!)
        XCTAssertTrue(StageDesks[id] === next)
        StageDesks.leave(id,next!)
        XCTAssertTrue(StageDesks[id] === first)
        StageDesks.register(id,next!)
        next = nil
        XCTAssertTrue(StageDesks[id] === first)
        XCTAssertNil(StageDesks[UUID()])
    }
}

@MainActor private final class TestDesk:StageDesk {
    var stageOn:Bool { true }
    func stageViews() -> [StageView] { [] }
    func stageDo(_ order:StageOrder,agent:String) throws -> String { "" }
    func stageOwner(of window:UInt32) -> String? { nil }
}
