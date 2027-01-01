import Foundation
import FoundationModels

/// The session of the answer being written, if the person turned tools on. Every engine looks here, so a new surface
/// only has to open a session around its call.
enum AgentRuntime {
    @TaskLocal static var session:AgentSession?
    /// Titles, summaries and exercises never use tools.
    static func session(for mode:String) -> AgentSession? {
        guard let session, ["chat","voice","dot","keyboard"].contains(mode), !session.tools.isEmpty else { return nil }
        return session
    }
}

// MARK: Apple's model

@available(iOS 26, *)
struct AppleAgentTool:Tool {
    let tool:AgentTool
    let session:AgentSession
    var name:String { tool.name }
    var description:String { tool.about }
    var parameters:GenerationSchema { Self.schema(tool) }

    func call(arguments:GeneratedContent) async throws -> String {
        let raw = AgentArguments(json:arguments.jsonString) ?? AgentArguments([:])
        // Its context is small, so a long result would push the question out.
        return String((await session.call(tool.name,raw)).prefix(2600))
    }
    static func schema(_ tool:AgentTool) -> GenerationSchema {
        let root = object(tool.name,tool.fields)
        return (try? GenerationSchema(root:root,dependencies:[])) ?? String.generationSchema
    }
    private static func object(_ name:String,_ fields:[AgentTool.Field]) -> DynamicGenerationSchema {
        DynamicGenerationSchema(name:name,properties:fields.map { field in
            .init(name:field.name,description:field.note,schema:kind(field,name + "_" + field.name),isOptional:!field.needed)
        })
    }
    private static func kind(_ field:AgentTool.Field,_ path:String) -> DynamicGenerationSchema {
        switch field.kind {
        case .text: DynamicGenerationSchema(type:String.self)
        case .number: DynamicGenerationSchema(type:Double.self)
        case .flag: DynamicGenerationSchema(type:Bool.self)
        case .choice(let options): DynamicGenerationSchema(name:path,anyOf:options)
        case .texts: DynamicGenerationSchema(arrayOf:DynamicGenerationSchema(type:String.self),maximumElements:12)
        case .list(let fields): DynamicGenerationSchema(arrayOf:object(path,fields),maximumElements:12)
        }
    }
}
