import XCTest
@testable import Veloxity

final class AIMemoryStore:AIVaultStore {
    let values = AICapture<[UUID:[AISecret]]>([:])
    func read(_ provider:UUID) throws -> [AISecret] { values.value[provider] ?? [] }
    func write(_ accounts:[AISecret],for provider:UUID) throws { values.change { $0[provider] = accounts } }
}
struct AIClosedTransport:AITransport {
    func send(_ request:URLRequest,_ provider:AIProvider) async throws -> (Data,HTTPURLResponse) { throw AIFault(.offline,"Closed.") }
    func open(_ request:URLRequest,_ provider:AIProvider) async throws -> (AsyncThrowingStream<Data,Error>,HTTPURLResponse) { throw AIFault(.offline,"Closed.") }
    func socket(_ request:URLRequest,_ provider:AIProvider) async throws -> any AISocket { throw AIFault(.offline,"Closed.") }
}
struct AIFakeAdapter:AIAdapter {
    var catalogue:[AIModel] = []
    var reply:@Sendable (AIRequest,AILine) throws -> [AIEvent] = { r,_ in [.text(r.messages.last?.text ?? ""),.stop(.done)] }
    static func events(_ list:[AIEvent]) -> AsyncThrowingStream<AIEvent,Error> {
        AIEventPipe.stream { send in for item in list { try await send(item) } }
    }
    func preview(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        var request = URLRequest(url:URL(string:line.provider.base)!)
        request.httpBody = try JSONEncoder().encode(r.messages)
        return request
    }
    func stream(_ r:AIRequest,_ line:AILine) -> AsyncThrowingStream<AIEvent,Error> {
        AIEventPipe.stream { send in for item in try reply(r,line) { try await send(item) } }
    }
    func models(_ line:AILine) async throws -> [AIModel] { catalogue }
    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        (texts.map { [Double($0.count)] },AIUsage(input:2))
    }
    func rerank(_ query:String,_ texts:[String],model:String,_ line:AILine) async throws -> [(index:Int,score:Double)] { [(0,1)] }
    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia { AIMedia(.audio,"audio/wav",Data(text.utf8)) }
    func hear(_ audio:AIMedia,language:String?,model:String,_ line:AILine) async throws -> String { String(decoding:audio.data,as:UTF8.self) }
    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia] { [AIMedia(.image,"image/png",Data(prompt.utf8))] }
    func film(_ prompt:String,from:[AIMedia],model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia {
        progress(1); return AIMedia(.video,"video/mp4",Data(prompt.utf8))
    }
}

class AIEngineCase:XCTestCase {
    var folder:URL!
    var vault:AIVault!
    var engine:AIEngine!
    var date:AICapture<Date>!
    private var saved:[AIDialect:any AIAdapter] = [:]
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        vault = AIVault(AIMemoryStore())
        let now = AICapture(Date()); date = now
        engine = try AIEngine(folder:folder,vault:vault,transport:AIClosedTransport(),now:{ now.value })
        saved = AIAdapters.all
        AIAdapters.all[.custom] = AIFakeAdapter()
    }
    override func tearDownWithError() throws {
        AIAdapters.all = saved
        engine = nil
        try FileManager.default.removeItem(at:folder)
    }
    func provider(_ name:String = "example",_ host:String = "example.invalid",price:Double = 1) -> AIProvider {
        var p = AIProvider(); p.name = name; p.service = name; p.base = "https://" + host; p.dialect = .custom; p.auth = .none
        var m = AIModel(name:name,provider:p.id)
        m.price = AIPrice(input:price,output:price,cached:price/2,cacheWritten:price)
        p.models = [m]; return p
    }
    func ask(_ places:[AIPlace],_ text:String = "Hi") -> AIAsk {
        AIAsk(AILabelled(AIRequest(model:"",messages:[AIMessage(.user,text)])),chain:places)
    }
    func answer(_ ask:AIAsk) async throws -> AIAnswer {
        var result = AIAnswer()
        for try await event in engine.stream(ask) { result.add(event) }
        return result
    }
    func failure(_ expected:AIFault.Kind,_ body:() async throws -> Void,file:StaticString = #filePath,line:UInt = #line) async {
        do { try await body(); XCTFail("Expected rejection",file:file,line:line) }
        catch { XCTAssertEqual((error as? AIFault)?.kind,expected,file:file,line:line) }
    }
}
