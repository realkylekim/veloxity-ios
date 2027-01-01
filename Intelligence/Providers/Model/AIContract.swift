import Foundation

/// Everything an adapter needs besides the request. The secret is only here for as long as the call lasts.
struct AILine:Sendable {
    var provider:AIProvider
    var secret:AISecret
    var transport:any AITransport
}
/// The only way out. The app puts its own network settings and proxies behind it, tests put a server of their own.
protocol AITransport:Sendable {
    /// Checks the status itself: anything but 2xx is an `AIFault`. The body of a refusal is read for the kind of fault and then dropped.
    func send(_ request:URLRequest,_ provider:AIProvider) async throws -> (Data,HTTPURLResponse)
    /// Pieces as they come. Only as many are read ahead as are asked for.
    func open(_ request:URLRequest,_ provider:AIProvider) async throws -> (AsyncThrowingStream<Data,any Error>,HTTPURLResponse)
    func socket(_ request:URLRequest,_ provider:AIProvider) async throws -> any AISocket
}
protocol AISocket:Sendable { func send(_ data:Data,text:Bool) async throws; func receive() async throws -> Data?; func close() async }

protocol AIAdapter:Sendable {
    /// Shows the exact request that would go out, for the preview. The secret in it is replaced by dots.
    func preview(_ request:AIRequest,_ line:AILine) throws -> URLRequest
    func stream(_ request:AIRequest,_ line:AILine) -> AsyncThrowingStream<AIEvent,any Error>
    func models(_ line:AILine) async throws -> [AIModel]
    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage)
    func rerank(_ query:String,_ texts:[String],model:String,_ line:AILine) async throws -> [(index:Int,score:Double)]
    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia
    func hear(_ audio:AIMedia,language:String?,model:String,_ line:AILine) async throws -> String
    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia]
    func film(_ prompt:String,from:[AIMedia],model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia
}
/// What a service does not have it says so.
extension AIAdapter {
    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) { throw AIFault(.unsupported,"This service has no embeddings.") }
    func rerank(_ query:String,_ texts:[String],model:String,_ line:AILine) async throws -> [(index:Int,score:Double)] { throw AIFault(.unsupported,"This service has no reranking.") }
    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia { throw AIFault(.unsupported,"This service has no speech.") }
    func hear(_ audio:AIMedia,language:String?,model:String,_ line:AILine) async throws -> String { throw AIFault(.unsupported,"This service has no transcription.") }
    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia] { throw AIFault(.unsupported,"This service makes no pictures.") }
    func film(_ prompt:String,from:[AIMedia],model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia { throw AIFault(.unsupported,"This service makes no video.") }
}
/// Filled by the adapters and by the custom one; the only place that knows which adapter speaks a dialect.
enum AIAdapters {
    nonisolated(unsafe) static var all:[AIDialect:any AIAdapter] = [:]
    static func of(_ dialect:AIDialect) throws -> any AIAdapter { guard let one = all[dialect] else { throw AIFault(.unsupported,"No adapter for \(dialect.rawValue).") }; return one }
}

/// How a service that nobody here knows is spoken to. Written in the builder or as JSON.
struct AICustom:Codable,Hashable,Sendable {
    enum Flow:String,Codable,CaseIterable,Sendable { case whole, sse, lines, socket }
    struct Call:Codable,Hashable,Sendable {
        var path = "", method = "POST"
        /// JSON in which "{{model}}", "{{system}}", "{{messages}}", "{{prompt}}", "{{tools}}", "{{limit}}", "{{temperature}}", "{{stream}}" and so on are filled in. A key whose value has nothing to fill in is left out.
        var body:AIJSON = [:]
        var flow = Flow.sse
        var headers:[String:String] = [:]
    }
    /// JSONPath into each piece, or into the whole answer.
    struct Reading:Codable,Hashable,Sendable {
        var text = "", whole = "", thinking = "", callID = "", callName = "", callArguments = "", input = "", output = "", cached = "", stop = "", fault = ""
        /// This text ends the stream, such as "[DONE]".
        var end = "[DONE]"
        /// Words of the service for why it stopped, to ours: done, tools, length, filtered.
        var stops:[String:String] = [:]
    }
    /// How one message is written.
    struct Saying:Codable,Hashable,Sendable { var user = "user", assistant = "assistant", system = "system", tool = "tool"; var role = "role", content = "content"; var separateSystem = false }
    var chat = Call(), reading = Reading(), saying = Saying()
    var list:Call?, listNames = "", listTitles = "", listContext = ""
    var embeddings:Call?, embeddingsVectors = ""
    /// Said by the person, since nobody else can.
    var abilities:[AIAbility] = [.text,.streaming]
}
