import Foundation

enum AIBuilder {
    static func register() { AIAdapters.all[.custom] = AICustomAdapter() }
}

struct AIServiceEntry:Sendable,Identifiable {
    let id:String, name:String, base:String, dialects:[AIDialect], auth:AIAuth
    let keyPage:URL?, local:Bool, port:Int?, headers:[String:String], check:String?, note:String
    init(_ id:String,_ name:String,_ base:String,_ note:String,_ key:String? = nil,
         _ dialects:[AIDialect] = [.openAIChat],_ auth:AIAuth = .bearer,
         check:String? = "/models",headers:[String:String] = [:],port:Int? = nil) {
        self.id = id; self.name = name; self.base = base; self.note = note
        self.keyPage = key.flatMap(URL.init(string:)); self.dialects = dialects; self.auth = auth
        self.check = check; self.headers = headers; self.local = port != nil
        self.port = port ?? (base.isEmpty ? nil : 443)
    }
    func provider(places:[String:String] = [:]) throws -> AIProvider {
        var p = AIProvider()
        p.service = id; p.name = name; p.base = base; p.auth = auth; p.headers = headers
        p.dialect = dialects[0]
        for k in ["project","region","resource","account"] where base.contains("{\(k)}") {
            guard let v = places[k], !v.isEmpty, v.utf8.count <= 128,
                  v.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
                throw AIFault(.setup,"Check the address parameter.",field:k)
            }
            p.place[k] = v
            p.base = p.base.replacingOccurrences(of:"{\(k)}",with:v)
        }
        if id == "vertex", places["region"] == "global" {
            p.base = p.base.replacingOccurrences(of:"global-aiplatform.",with:"aiplatform.")
        }
        if id == "other" { p.custom = AICustom() }
        if id == "github" { p.isOn = false }
        return p
    }
}

enum AICatalogue {
    static func entry(_ id:String) -> AIServiceEntry? { all.first { $0.id == id } }
    private static func local(_ id:String,_ name:String,_ port:Int,_ note:String,_ auth:AIAuth = .none) -> AIServiceEntry {
        let ollama = id == "ollama"
        return .init(id,name,"http://localhost:\(port)" + (ollama ? "" : "/v1"),note,nil,
                     ollama ? [.ollama,.openAIChat] : [.openAIChat],auth,check:ollama ? "/api/tags" : "/models",port:port)
    }
    static let all:[AIServiceEntry] = [
        .init("openai","OpenAI","https://api.openai.com/v1","Use a project key.","https://platform.openai.com/api-keys",[.openAIResponses,.openAIChat]),
        .init("anthropic","Anthropic","https://api.anthropic.com/v1","Uses the Messages API.","https://platform.claude.com/settings/keys",[.anthropic],.header(name:"x-api-key",prefix:""),headers:["anthropic-version":"2023-06-01"]),
        .init("gemini","Google Gemini","https://generativelanguage.googleapis.com/v1beta","Use a Google AI Studio key.","https://aistudio.google.com/apikey",[.gemini],.header(name:"x-goog-api-key",prefix:"")),
        .init("xai","xAI","https://api.x.ai/v1","Use a team key.","https://console.x.ai/",[.openAIResponses,.openAIChat]),
        .init("mistral","Mistral AI","https://api.mistral.ai/v1","Use a workspace key.","https://console.mistral.ai/api-keys"),
        .init("cohere","Cohere","https://api.cohere.com","Chat uses v2. Model listing uses v1.","https://dashboard.cohere.com/api-keys",[.cohere],check:"/v1/models"),
        .init("ai21","AI21 Labs","https://api.ai21.com/studio/v1","Use an AI21 Studio key.","https://studio.ai21.com/account/api-key"),
        .init("perplexity","Perplexity","https://api.perplexity.ai","Use the search chat endpoint.","https://www.perplexity.ai/account/api/keys",check:nil),
        .init("deepseek","DeepSeek","https://api.deepseek.com","Use the platform API key.","https://platform.deepseek.com/api_keys"),
        .init("openrouter","OpenRouter","https://openrouter.ai/api/v1","Routes calls to third parties.","https://openrouter.ai/settings/keys",[.openAIChat,.openAIResponses],check:"/key"),
        .init("groq","Groq","https://api.groq.com/openai/v1","Uses the OpenAI compatibility endpoint.","https://console.groq.com/keys",[.openAIChat,.openAIResponses]),
        .init("cerebras","Cerebras","https://api.cerebras.ai/v1","Use an inference key.","https://cloud.cerebras.ai/platform/api-keys"),
        .init("together","Together AI","https://api.together.ai/v1","Access depends on the project.","https://api.together.ai/settings/api-keys"),
        .init("fireworks","Fireworks AI","https://api.fireworks.ai/inference/v1","Use the inference endpoint.","https://fireworks.ai/account/api-keys"),
        .init("sambanova","SambaNova","https://api.sambanova.ai/v1","Use a Cloud key.","https://cloud.sambanova.ai/apis"),
        .init("replicate","Replicate","https://api.replicate.com/v1","Predictions can run asynchronously.","https://replicate.com/account/api-tokens",[.replicate],check:"/account"),
        .init("huggingface","Hugging Face","https://router.huggingface.co/v1","Enable inference providers on the token.","https://huggingface.co/settings/tokens",[.huggingFace,.openAIChat],check:nil),
        .init("azure","Azure OpenAI","https://{resource}.openai.azure.com/openai/v1","Supply the resource and use deployment names.","https://portal.azure.com/",[.openAIResponses,.openAIChat],.header(name:"api-key",prefix:"")),
        .init("bedrock","Amazon Bedrock","https://bedrock-runtime.{region}.amazonaws.com","Use regional SigV4 credentials.","https://console.aws.amazon.com/iam/",[.bedrock],.aws,check:nil),
        .init("vertex","Vertex AI","https://{region}-aiplatform.googleapis.com/v1/projects/{project}/locations/{region}/publishers/google","Use a Google service account.","https://console.cloud.google.com/iam-admin/serviceaccounts",[.gemini],.google,check:nil),
        .init("cloudflare","Cloudflare Workers AI","https://api.cloudflare.com/client/v4/accounts/{account}/ai","Grant Workers AI access.","https://dash.cloudflare.com/profile/api-tokens",[.cloudflare],check:"/models/search"),
        .init("github","GitHub Models","https://models.github.ai/inference","Retired by GitHub. Retained for existing profiles.","https://github.com/settings/tokens",check:nil,headers:["X-GitHub-Api-Version":"2022-11-28"]),
        local("ollama","Ollama",11434,"Uses the native API."),
        local("lmstudio","LM Studio",1234,"Start the developer server."),
        local("llamacpp","llama.cpp",8080,"Connect to llama-server."),
        local("vllm","vLLM",8000,"Connect to the serving process."),
        local("sglang","SGLang",30000,"Connect to the model server."),
        local("localai","LocalAI",8080,"Uses the local OpenAI endpoint."),
        local("litellm","LiteLLM",4000,"The proxy may route requests off device.",.bearer),
        local("jan","Jan",1337,"Enable the local API server.",.bearer),
        local("koboldcpp","KoboldCpp",5001,"Uses the compatibility API."),
        .init("other","Other","","Define the request and response mapping.",nil,[.custom,.openAIChat],.none,check:nil)
    ]
}
