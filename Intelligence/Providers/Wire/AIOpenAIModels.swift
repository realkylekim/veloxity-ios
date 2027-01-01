import Foundation

extension AIOpenAIBase {
    func models(_ line:AILine) async throws -> [AIModel] {
        let f = AIOpenAIFlavor(line.provider)
        let json:AIJSON
        do { json = try await fetch(f.request(f.nativeList ?? f.list,line),line) }
        catch let fault as AIFault where f.nativeList != nil && (fault.status == 404 || fault.status == 405) {
            json = try await fetch(f.request(f.list,line),line)
        }
        guard let items = json["data"]?.list ?? json["models"]?.list ?? json["value"]?.list ?? json.list else { throw AIWireLimit.invalid }
        return items.compactMap { f.model($0,line.provider.id) }
    }
    func transfer(_ request:URLRequest,_ line:AILine) async throws -> (Data,HTTPURLResponse) {
        try await AIRetry.run(line.provider.network) { try await line.transport.send(request,line.provider) }
    }
    func fetch(_ request:URLRequest,_ line:AILine) async throws -> AIJSON {
        let (data,_) = try await transfer(request,line)
        guard let json = try? AIJSON(data:data) else { throw AIWireLimit.invalid }
        if json["error"]?.isNull == false { throw AIWireFault.service(json) }
        return json
    }
}

extension AIOpenAIFlavor {
    private static let abilities:[String:AIAbility] = [
        "text":.text,"chat":.text,"completion":.text,"chat_completion":.text,"chat_completions":.text,"llm":.text,
        "trained_for_tool_use":.tools,"tool_use":.tools,"function_calls":.tools,
        "reasoning":.reasoning,"reasoning_effort":.reasoning,"thinking":.reasoning,"vision":.vision,
        "image_generation":.imageMaking,"image_editing":.imageEditing,"transcription":.transcription,
        "speech":.speech,"realtime":.realtime,"video_generation":.videoMaking,"embedding":.embeddings,
        "embeddings":.embeddings,"rerank":.reranking,"reranking":.reranking,"translation":.translation,
        "tools":.tools,"tool_choice":.tools,"tool_calling":.tools,"function_calling":.tools,"tool_calls":.tools,
        "parallel_tool_calls":.parallelTools,"structured_outputs":.structured,"structured_output":.structured,
        "response_format":.structured,"json_schema":.structured,"computer_use":.computer,
        "web_search":.webSearch,"web_search_options":.webSearch,"code_interpreter":.code,
        "caching":.caching,"prompt_caching":.caching,"stream":.streaming,"streaming":.streaming,
        "audio_transcription":.transcription,"audio_input":.hearing,"audio_output":.speech
    ]
    func model(_ x:AIJSON,_ provider:UUID) -> AIModel? {
        let key = x["id"]?.text ?? x["model"]?.text ?? x["key"]?.text
        guard let id = key ?? x["name"]?.text ?? x.text, !id.isEmpty else { return nil }
        let title = x["display_name"]?.text ?? x["displayName"]?.text ?? x["name"]?.text
        var m = AIModel(name:id,title:title == id ? nil : title,provider:provider)
        func first(_ fields:[String]) -> Int? { fields.lazy.compactMap { x[$0]?.int }.first(where:{ $0 > 0 }) }
        let limits = x["limits"], top = x["top_provider"]
        m.context = first(["context_length","max_context_length","context_window","max_model_len","max_prompt_length",
                           "max_input_tokens","contextLength","context_window_size","max_sequence_length","maxContextLength"])
        if m.context == nil { m.context = limits?["max_context_length"]?.int ?? limits?["max_input_tokens"]?.int }
        if m.context == nil { m.context = top?["context_length"]?.int ?? x["meta"]?["n_ctx_train"]?.int }
        m.limit = first(["max_completion_tokens","max_output_tokens","max_output_length","maxOutputTokens","max_tokens"])
        if m.limit == nil { m.limit = limits?["max_completion_tokens"]?.int ?? limits?["max_output_tokens"]?.int ?? top?["max_completion_tokens"]?.int }
        func fact(_ ability:AIAbility,_ value:Bool = true) { m.facts[ability] = AIFact(answer:value ? .yes:.no,source:.service) }
        func capability(_ name:String,_ enabled:Bool = true) {
            let key = name.lowercased().replacingOccurrences(of:"-",with:"_")
            if let a = Self.abilities[key] { fact(a,enabled) }
        }
        if let type = x["type"]?.text { capability(type) }
        for key in ["supported_parameters","supported_endpoints","supported_features","capabilities","features"] {
            for item in x[key]?.list ?? [] { if let name = item.text { capability(name) } }
            for (name,value) in x[key]?.object ?? [:] {
                if let enabled = value.bool ?? value["supported"]?.bool { capability(name,enabled) }
            }
        }
        let arch = x["architecture"] ?? x["modalities"] ?? x
        let inputs = arch["input_modalities"] ?? arch["input"] ?? x["input_modalities"] ?? x["supported_input_modalities"]
        for input in inputs?.list ?? [] {
            switch input.text?.lowercased() {
            case "image","image_url": fact(.vision)
            case "video": fact(.videoSeeing)
            case "file","pdf","document": fact(.reading)
            case "audio": fact(.hearing)
            default: break
            }
        }
        let outputs = arch["output_modalities"] ?? arch["output"] ?? x["output_modalities"] ?? x["supported_output_modalities"]
        for output in outputs?.list ?? [] {
            switch output.text?.lowercased() {
            case "image": fact(.imageMaking)
            case "text": fact(.text)
            case "audio": fact(.speech)
            case "video": fact(.videoMaking)
            case "embedding","embeddings": fact(.embeddings)
            default: break
            }
        }
        for (name,value) in x.object ?? [:] where name.hasPrefix("supports_") {
            if let enabled = value.bool { capability(String(name.dropFirst(9)),enabled) }
        }
        let options = x["capabilities"]?["reasoning"]?["allowed_options"]
        let efforts = x["supported_reasoning_efforts"] ?? x["reasoning_efforts"] ?? x["capabilities"]?["reasoning_effort"]?["values"] ?? options
        if let values = efforts?.list?.compactMap({ $0.text }).compactMap({ AIRequest.Effort(rawValue:$0 == "none" ? "off" : $0) }), !values.isEmpty {
            m.efforts = values; fact(.reasoning)
        }
        m.price = price(x)
        return m
    }
    private func price(_ x:AIJSON) -> AIPrice? {
        let p = x["pricing"]
        func amount(_ value:AIJSON?,_ scale:Double) -> Double? {
            guard let n = value?.double, n >= 0, (n*scale).isFinite else { return nil }
            return n*scale
        }
        func prices(_ input:AIJSON?,_ output:AIJSON?,_ cached:AIJSON?,_ written:AIJSON?,_ scale:Double) -> AIPrice? {
            guard let a = amount(input,scale), let b = amount(output,scale) else { return nil }
            return AIPrice(input:a,output:b,cached:amount(cached,scale),cacheWritten:amount(written,scale))
        }
        if router || service == "cerebras" {
            return prices(p?["prompt"],p?["completion"],p?["input_cache_read"],p?["input_cache_write"],1e6)
        }
        if ["xai","grok"].contains(service) {
            return prices(x["prompt_text_token_price"],x["completion_text_token_price"],x["cached_prompt_token_price"],nil,0.0001)
        }
        if ["together","togetherai"].contains(service) {
            return prices(p?["input"],p?["output"],p?["cached_input"],nil,1)
        }
        return prices(x["input_cost_per_token"],x["output_cost_per_token"],x["cache_read_input_token_cost"],x["cache_creation_input_token_cost"],1e6)
    }
}
