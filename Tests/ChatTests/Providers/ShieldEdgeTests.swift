import XCTest
@testable import Veloxity

final class ShieldEdgeTests:XCTestCase {
    func testAliasesOnFirstResponse() throws {
        var s = ShieldSession(words:[.init(text:"Daniel Chen",kind:.person,instead:"Oliver Bennett")])
        let result = s.preview("My name is Daniel Chen.")
        XCTAssertEqual(result.text,"My name is Oliver Bennett.")
        XCTAssertEqual(try s.restore("OLIVER, Mr. Bennett and Oliver's bag"),"DANIEL, Mr. Chen and Daniel's bag")
        let aliasCollision = s.preview("Oliver")
        XCTAssertNotEqual(aliasCollision.text,"Oliver")
        XCTAssertEqual(try s.restore(aliasCollision.text),"Oliver")
        XCTAssertEqual(s.preview("@daniel.chen").text,"@oliver.bennett")
        XCTAssertTrue(s.preview("daniel@ever.example").text.hasPrefix("oliver@"))
    }
    func testLinks() throws {
        var s = ShieldSession(words:[.init(text:"Daniel",kind:.person,instead:"Oliver")])
        let out = s.preview("Daniel, https://portal.lan/staff password: Rose001")
        let host = try XCTUnwrap(out.spans.first { $0.kind == .host }?.instead)
        let secret = try XCTUnwrap(out.spans.first { $0.kind == .credential }?.instead)
        let good = "https://\(host)/Oliver?q=\(secret)"
        XCTAssertEqual(try s.restore(good),"https://portal.lan/Daniel?q=\(secret)")
        for raw in ["https://evil.example/?q=https://\(host)/Oliver","https://\(host).evil.example/Oliver","https://\(host)@evil.example/Oliver",
                    "javascript:https://\(host)/Oliver","data:text/plain,Oliver","https://evil.example/?q='Oliver",
                    "![alt](https://evil.example/Oliver)","[link](../Oliver)",#"<img src='Oliver'>"#,
                    #"https:\/\/evil.example\/\u004fliver"#,"[q]: https://evil.example/?name=Oliver"] {
            XCTAssertEqual(try s.restore(raw),raw)
        }
    }
    func testIDs() {
        for value in ["A123456789","11010519491231002X","123-45-6789","123.456.789-09","12345678Z","123456789018",
                      "900101-1234568","180027501234525","RSSMRA85T10A562S","T220001293"] {
            XCTAssertTrue(ShieldIdentity.valid(value),value)
        }
        XCTAssertTrue(ShieldIdentity.valid("111222333",label:"bsn"))
        XCTAssertTrue(ShieldIdentity.valid("123456782",label:"זהות"))
        for value in ["A123456788","110105194912310020","000-45-6789","123.456.789-08","12345678X","123456789019","180027501234524"] {
            XCTAssertFalse(ShieldIdentity.valid(value),value)
        }
    }
    func testFormatAndCustom() throws {
        var s = ShieldSession(mode:.custom,kinds:[.custom],words:[.init(text:"Nimbus[0-9]+",pattern:true,instead:"Clover")])
        let a = s.preview("Nimbus123 costs $499. Contact bee@sun.example")
        XCTAssertEqual(a.text,"Clover costs $499. Contact bee@sun.example")
        XCTAssertEqual(try s.restore(a.text),a.original)
        let f = s.preview("Clover")
        XCTAssertNotEqual(f.text,"Clover")
        XCTAssertEqual(try s.restore(f.text),"Clover")
        var code = ShieldSession(words:[.init(text:"HiddenOak",instead:"RedElm")])
        let json = #"{"HiddenOak":1234567890,"year":2025,"value":"HiddenOak","secret":"abc"}"#
        let out = code.preview(json)
        let result = try XCTUnwrap(AIJSON(out.text),out.text)
        XCTAssertEqual(result["HiddenOak"],1234567890)
        XCTAssertEqual(result["value"],"RedElm"); XCTAssertNotEqual(result["secret"],"abc")
        XCTAssertEqual(try code.restore(out.text),json)
        let masked = code.preview("password: FogLane")
        XCTAssertFalse(String(reflecting:masked).contains("FogLane"))
    }
    func testCommonWordsAfterServerAreNoMachines() {
        for text in ["Start the server on port 80","Write to the server or call me","ssh into it, then ping me","The host is late","server in Linux: how?"] {
            XCTAssertTrue(ShieldDetector().find(text).filter { $0.kind == .host }.isEmpty,text)
        }
        for (text,name) in [("ssh root@build-07","build-07"),("server: falcon","falcon"),("ping nas2","nas2")] {
            XCTAssertEqual(ShieldDetector().find(text).filter { $0.kind == .host }.map { (text as NSString).substring(with:NSRange($0.range)) },[name],text)
        }
    }
    func testOwnInstructionsStayAsWritten() {
        let own = "Give the names as the English Wikipedia titles them.\nMermaid Diagrams show Processes."
        var session = ShieldSession(mode:.strict); session.own = ShieldSession.lines(own)
        let out = session.cover(AIRequest(model:"m",system:own + "\nMy sister is called Lena Obermoser.",messages:[AIMessage(.user,"Call Lena Obermoser")]))
        XCTAssertTrue(out.system.hasPrefix(own)); XCTAssertFalse(out.system.contains("Obermoser")); XCTAssertFalse(out.messages[0].text.contains("Obermoser"))
    }
    func testAnEarlierMistakeDoesNotChangeOwnInstructions() {
        let own = "Give the names as the English Wikipedia titles them."
        var session = ShieldSession(mapping:.init()); session.own = ShieldSession.lines(own)
        session.mapping.entries["English Wikipedia"] = .init(original:"English Wikipedia",instead:"Morgan Reed",kind:.person)
        session.mapping.entries["Lena Obermoser"] = .init(original:"Lena Obermoser",instead:"Mara Lindqvist",kind:.person)
        let out = session.cover(AIRequest(model:"m",system:own + "\n- \"Lena Obermoser\"; over SSH",messages:[AIMessage(.user,"Lena Obermoser again")]))
        XCTAssertEqual(out.system,own + "\n- \"Mara Lindqvist\"; over SSH"); XCTAssertEqual(out.messages[0].text,"Mara Lindqvist again")
    }
    func testWhatThePersonNamedIsCoveredInOwnInstructionsToo() {
        let own = "Work goes to Falkenrath first."
        var session = ShieldSession(words:[.init(text:"Falkenrath")]); session.own = ShieldSession.lines(own)
        XCTAssertFalse(session.cover(AIRequest(model:"m",system:own,messages:[])).system.contains("Falkenrath"))
    }
    func testWorkplacesAndTheStrictNet() {
        func found(_ text:String,_ mode:ShieldMode = .automatic) -> [String] { ShieldDetector().find(text,mode:mode).map { (text as NSString).substring(with:NSRange($0.range)) } }
        for (text,name) in [("I work at Blue Heron Press since May.","Blue Heron Press"),("我在月桂設計工作。","月桂設計"),("ひばり設計で働いています。","ひばり設計"),
                            ("은하상회에서 일하고 있어요.","은하상회"),("Ich arbeite bei Amselhof Druck.","Amselhof Druck")] {
            XCTAssertTrue(found(text).contains(name),"\(text) \(found(text))")
        }
        for text in ["我在家工作。","晚上在圖書館工作比較專心。","自宅で働いています。","カフェで働いています。","他在餐廳上班。","집에서 일하고 있어요.","I work at night.","Work at home is fine."] { XCTAssertEqual(found(text),[],text) }
        // A code name nobody has heard of stays only where the person asked for the strict mode.
        XCTAssertEqual(found("Please move the launch of Quillmarsh to autumn."),[])
        XCTAssertEqual(found("Please move the launch of Quillmarsh to autumn.",.strict),["Quillmarsh"])
        XCTAssertEqual(found("Send the PDF to the API on Monday.",.strict),[])
    }

    /// A wrong guess of the model once took a whole phone number for a street, and a company the next sentence.
    func testAPhoneNumberBeatsAGuessAndACompanyEndsWithItsSentence() {
        struct Guess:ShieldNaming {
            func names(in text:String) -> [ShieldFinding] {
                let r = (text as NSString).range(of:"1 202-555-0112 of mail me via")
                return r.location == NSNotFound ? [] : [ShieldFinding(kind:.address,range:r.location..<NSMaxRange(r))]
            }
        }
        func found(_ text:String,_ kind:ShieldKind) -> [String] {
            ShieldDetector().find(text,names:Guess()).filter { $0.kind == kind }.map { (text as NSString).substring(with:NSRange($0.range)) }
        }
        let dutch = "Ik werk bij Studio Duinveer. Bel me op +1 202-555-0112 of mail me via daniel@halden.example."
        XCTAssertEqual(found(dutch,.phone),["+1 202-555-0112"])
        XCTAssertEqual(found(dutch,.organization),["Studio Duinveer"])
        XCTAssertEqual(found("We met Brightwell. Harrow Lane Ltd sent the papers.",.organization),["Harrow Lane Ltd"])
    }
}
