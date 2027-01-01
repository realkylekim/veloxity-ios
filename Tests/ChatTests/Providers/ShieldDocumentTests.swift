import Compression
import XCTest
@testable import Veloxity

final class ShieldDocumentTests:XCTestCase {
    private let job = ShieldMediaJob(mode:.automatic,find:{ _ in [] },faces:false)
    private func text(_ string:String,_ mime:String) throws -> String {
        try ShieldDocument.read(AIMedia(.document,mime,Data(string.utf8)))
    }
    func testTextFormats() throws {
        for (mime,s) in [("text/plain; charset=utf-8","天空"),("text/markdown","## Moonstone"),
                         ("text/csv","A,B\n7,9"),("application/json",#"{"foo":12}"#)] {
            XCTAssertEqual(try text(s,mime),s)
        }
        XCTAssertEqual(try text(#"{"mail":"demo\u0040example.invalid"}"#,"application/json"),
                       #"{"mail":"demo@example.invalid"}"#)
        let html = try text("""
            <!-- HIDDEN --><div title='Sky &amp; Sea'>har<b>bor</b></div>
            <img alt="FAKE" src="https://example.invalid/test"><a data-a=MOON href='mailto:demo&#64;example.invalid'>star</a>
            <script>doNotKeep()</script><style>body { display:none }</style>
            ""","text/html")
        for s in ["Sky & Sea","harbor","FAKE","https://example.invalid/test","MOON","demo@example.invalid","star"] {
            XCTAssertTrue(html.contains(s),html)
        }
        for s in ["HIDDEN","doNotKeep","display:none"] { XCTAssertFalse(html.contains(s)) }
        XCTAssertTrue(try text(#"{\rtf1\ansi Hello \b Moon\b0}"#,"application/rtf").contains("Hello Moon"))
        XCTAssertEqual(try text(#"{\rtf1\ansi Forest\page Lake}"#,"text/rtf"),"[Page 1]\nForest\n[Page 2]\nLake")
        XCTAssertThrowsError(try text(String(repeating:"X\u{c}",count:200),"text/plain"))
        XCTAssertThrowsError(try text(#"{\rtf1{{broken}"#,"text/rtf"))
        let utf16 = try XCTUnwrap("花園".data(using:.utf16))
        XCTAssertEqual(try ShieldDocument.read(AIMedia(.document,"text/plain",utf16)),"花園")
    }
    func testBadDocumentsAndLimits() async throws {
        let cleaner = ShieldMediaCleaner()
        let limit = 2*1024*1024
        XCTAssertEqual(try text(String(repeating:"a",count:limit),"text/plain").utf8.count,limit)
        for (mime,bytes) in [("text/plain",Data(repeating:65,count:limit+1)),("text/plain",Data([0xff,0,1])),
            ("application/json",Data("[broken".utf8)),("text/html",Data("<a title='unfinished>".utf8)),
            ("application/rtf",Data(#"{\rtf1{\object fake}}"#.utf8)),("text/rtf",Data("no".utf8)),
            ("application/octet-stream",Data("unknown".utf8)),("text/plain",Data())] {
            guard case .unsafe(.document) = await cleaner.clean(AIMedia(.document,mime,bytes),job)
            else { return XCTFail("Accepted \(mime)") }
        }
    }

    func testOnlyTranscriptCanLeave() async throws {
        let data = Data([1,2,3])
        let input = AIMedia(.audio,"audio/aac",data,name:"private.m4a")
        let cleaner = ShieldMediaCleaner { bytes,mime in
            XCTAssertEqual(bytes,data); XCTAssertEqual(mime,"audio/aac")
            return "The painted comet"
        }
        guard case .text(let s,let counts) = await cleaner.clean(input,job) else { return XCTFail() }
        XCTAssertEqual(s,"[Transcript]\nThe painted comet"); XCTAssertTrue(counts.isEmpty)
        for absent in [ShieldMediaCleaner(),ShieldMediaCleaner { _,_ in nil },ShieldMediaCleaner { _,_ in "\n" }] {
            guard case .unsafe(.audio) = await absent.clean(input,job) else { return XCTFail() }
        }
        guard case .unsafe(.video) = await cleaner.clean(AIMedia(.video,"video/mp4",data),job) else { return XCTFail() }
    }

    private func zip(_ files:[(String,String)],compressed:Bool = true,flags:Int = 0,
                     claimed:Int? = nil,corrupt:Bool = false) throws -> Data {
        func short(_ n:Int) -> Data { withUnsafeBytes(of:UInt16(n).littleEndian) { Data($0) } }
        func long(_ n:Int) -> Data { withUnsafeBytes(of:UInt32(n).littleEndian) { Data($0) } }
        var body = Data(), directory = Data()
        for (path,text) in files {
            let input = Data(text.utf8), name = Data(path.utf8)
            let bytes = compressed ? try (input as NSData).compressed(using:.zlib) as Data : input
            let crc = Int(ShieldZip.checksum(input)) ^ (corrupt ? 1 : 0)
            var fields = short(20) + short(flags) + short(compressed ? 8 : 0) + long(0)
            fields += long(crc) + long(bytes.count) + long(claimed ?? input.count)
            fields += short(name.count) + short(0)
            directory += long(0x02014b50) + short(20) + fields
            directory += Data(repeating:0,count:10) + long(body.count) + name
            body += long(0x04034b50) + fields + name + bytes
        }
        var end = long(0x06054b50) + long(0) + short(files.count) + short(files.count)
        end += long(directory.count) + long(body.count) + short(0)
        return body + directory + end
    }

    private func office(_ data:Data,_ ext:String) throws -> String {
        try ShieldDocument.read(AIMedia(.document,"application/octet-stream",data,name:"file." + ext))
    }
    func testOffice() throws {
        XCTAssertEqual(ShieldZip.checksum(Data("123456789".utf8)),0xcbf43926)
        let doc = #"<w:document xmlns:w="urn:word"><w:body><w:p><w:r><w:t>MO</w:t><w:t>ON</w:t></w:r></w:p><w:br w:type="page"/><w:t>星</w:t></w:body></w:document>"#
        for mode in [false,true] {
            let data = try zip([("word/document.xml",doc),("word/media/blob","DO NOT KEEP")],compressed:mode)
            XCTAssertEqual(try office(data,"docx"),"[Page 1]\nMOON\n\n[Page 2]\n星")
        }
        let sheets = try zip([("xl/sharedStrings.xml","<sst><si><t>Red</t><t>wood</t></si></sst>"),
            ("xl/worksheets/sheet2.xml","<worksheet><row><c><v>789</v></c></row></worksheet>"),
            ("xl/worksheets/sheet1.xml",#"<worksheet><row><c t="s"><v>0</v></c><c><is><t>Blue</t></is></c></row></worksheet>"#)])
        XCTAssertEqual(try office(sheets,"xlsx"),"[Sheet 1]\nRedwood\tBlue\t\n\n[Sheet 2]\n789\t\n")
        let slides = try zip([("ppt/slides/slide10.xml","<sld><t>Last</t></sld>"),
                              ("ppt/slides/slide2.xml","<sld><t>First</t></sld>")])
        XCTAssertEqual(try office(slides,"pptx"),"[Slide 1]\nFirst\n[Slide 2]\nLast")
    }

    func testHostileArchives() throws {
        let path = "word/document.xml", xml = "<document><t>MOON</t></document>", files = [(path,xml)]
        let good = try zip(files)
        for i in 0..<good.count { XCTAssertThrowsError(try office(good.prefix(i),"docx")) }
        for data in [try zip(files,flags:1),try zip(files,corrupt:true),try zip(files,claimed:Int(UInt32.max)),
            try zip(files,claimed:1),try zip(files+files),try zip(files+[("../bad","evil")]),
            try zip([(path,"<document><t>unfinished")]),try zip([(path,"<!DOCTYPE a [<!ENTITY z 'x'>]>" + xml)]),
            try zip([(path,"<document><t>" + String(repeating:"z",count:4*1024*1024) + "</t></document>")]),
            try zip([(path,"<document><t>x</t>" + String(repeating:"<br type='page'/>",count:200) + "</document>")])] {
            XCTAssertThrowsError(try office(data,"docx"))
        }
        let many = try zip((1...201).map { ("ppt/slides/slide\($0).xml","<sld><t>Sample</t></sld>") })
        XCTAssertThrowsError(try office(many,"pptx"))
    }
}
