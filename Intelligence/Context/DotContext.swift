import Foundation
import NaturalLanguage

/// One ephemeral snapshot per inference attempt. No cached identity or chat history.
/// Values are supplied by the runtime, never parsed from a user message.
enum DotContext {
    enum Section:String, Codable, CaseIterable {
        case identity, personality, temporal, user, relationship, memory, environment, skill, agent, conversation
    }
    enum Route:Equatable {
        case apple, local, provider, cloud
        var privateInference:Bool { self == .apple || self == .local }
        var label:String {
            switch self {
            case .apple: "Apple Foundation Models"
            case .local: "llama.cpp"
            case .provider: "custom provider"
            case .cloud: "Xythera Cloud"
            }
        }
        @MainActor static var device:Self { LocalModel.enabled ? .local : .apple }
    }
    struct Block {
        let section:Section
        let source:String
        let priority:Int
        let data:[String:String]
        var line:String {
            let string = (try? JSONSerialization.data(withJSONObject:data,options:[.sortedKeys,.withoutEscapingSlashes]))
                .map { String(decoding:$0,as:UTF8.self) } ?? "{}"
            return section.rawValue + ".v1 " + string.replacingOccurrences(of:"<",with:"\\u003c")
                .replacingOccurrences(of:">",with:"\\u003e").replacingOccurrences(of:"[INST]",with:"\\u005bINST]")
                .replacingOccurrences(of:"[/INST]",with:"\\u005b/INST]")
        }
    }
    struct Result {
        let instructions:String
        let included:[Block]
        let omitted:[String]
        let estimate:Int
        let tier:ModelTier
        let sampling:SamplingProfile
        let analysis:ConversationalTurnAnalyzer.Analysis
        let dialogueHistory:[String]
    }
    static let policy = """
    You are the user's personal Dot in Xythera. Respond naturally, thoughtfully, and in character without reciting rules or metadata.
    """
    // Estimates guide packing only. The serving tokenizer has final authority.
    static func tokens(_ string:String) -> Int {
        let latin = string.utf8.reduce(0) { $0 + ($1 < 128 ? 1 : 0) }
        return (latin + 2)/3 + (string.utf8.count - latin + 1)/2
    }
    static func clock(_ now:Date,zone:TimeZone,previous:Date?) -> [String:String] {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        var fields = ["now":formatter.string(from:now),"zone":zone.identifier,
                      "weekday":calendar.weekdaySymbols[calendar.component(.weekday,from:now)-1]]
        if let previous, previous <= now {
            fields["lastContact"] = formatter.string(from:previous)
            fields["secondsSince"] = String(Int(now.timeIntervalSince(previous)))
            fields["calendarDaysSince"] = String(calendar.dateComponents([.day],from:calendar.startOfDay(for:previous),
                                                                           to:calendar.startOfDay(for:now)).day ?? 0)
        }
        if let yesterday = calendar.date(byAdding:.day,value:-1,to:calendar.startOfDay(for:now)) {
            fields["yesterday"] = String(formatter.string(from:yesterday).prefix(10))
        }
        var iso = Calendar(identifier:.iso8601)
        iso.timeZone = zone
        if let start = iso.dateInterval(of:.weekOfYear,for:now)?.start,
           let last = iso.date(byAdding:.day,value:-7,to:start) {
            fields["previousISOWeekStart"] = String(formatter.string(from:last).prefix(10))
        }
        // A time zone alone doesn't establish hemisphere or a local climate.
        return fields
    }

    // Suppress control tokens in untrusted content *before* the GGUF template
    // adds its own delimiters. Keep the transcript and user-visible text intact.
    static func literal(_ s:String) -> String {
        s.replacingOccurrences(of:"<|",with:"<\u{200B}|")
            .replacingOccurrences(of:"[INST]",with:"[\u{200B}INST]")
            .replacingOccurrences(of:"[/INST]",with:"[\u{200B}/INST]")
            .replacingOccurrences(of:"</s>",with:"<\u{200B}/s>")
            .replacingOccurrences(of:"<start_of_turn>",with:"<\u{200B}start_of_turn>")
            .replacingOccurrences(of:"<end_of_turn>",with:"<\u{200B}end_of_turn>")
    }

    static func terms(_ query:String) -> Set<String> {
        let tokenizer = NLTokenizer(unit:.word)
        let part = String(query.lowercased().prefix(768))
        tokenizer.string = part
        var result = Set<String>()
        tokenizer.enumerateTokens(in:part.startIndex..<part.endIndex) { range,_ in
            let term = String(part[range])
            if term.utf8.count >= 3 { result.insert(term) }
            return result.count < 32
        }
        return result
    }

    static func pack(_ blocks:[Block],budget:Int) -> Result {
        var text = policy, seen = Set<String>(), included:[Block] = [], omitted:[String] = []
        for block in blocks.sorted(by:{ $0.priority > $1.priority }) where !block.data.isEmpty {
            let line = block.line
            guard seen.insert(line).inserted else { continue }
            if block.priority >= 95 || tokens(text) + tokens(line) + 1 <= budget {
                text += "\n" + line
                included.append(block)
            } else { omitted.append(block.source) }
        }
        let analysis = ConversationalTurnAnalyzer.analyze(query:"",historyTurns:[],voice:false)
        let sampling = SamplingProfile.resolve(tier:.cloud,mode:"chat",effort:"auto",voice:false)
        return Result(instructions:text,included:included,omitted:omitted,estimate:tokens(text),
                      tier:.cloud,sampling:sampling,analysis:analysis,dialogueHistory:[])
    }

    @MainActor static func compile(route:Route, query:String, thread:LocalThread?, rules:String,
        profile:BotProfile = .current, selected:StudioDot? = nil, deviceOwner:Bool,
        reason:String, voice:Bool = false, effort:String = "auto", pendingCount:Int? = nil, hasImages:Bool = false,
        voiceTurns:[LocalTurn]? = nil, now:Date = Date(), zone:TimeZone = .autoupdatingCurrent,
        language:String = AppLocalePreferences.shared.effectiveAIConversationLanguage) -> Result {
        let model = route == .local ? LocalModel.selected : nil
        let customModel = route == .provider ? CustomProvider.selected : nil
        let tier = ModelTier.classify(route:route,modelName:model?.name ?? customModel,contextLength:model?.context)
        let constrained = ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState != .nominal
        let capacity = min(constrained && route == .local ? 2048 : 4096,model?.context ?? 4096)
        let budget = min(tier.systemTokenBudget, route.privateInference ? max(240,min(capacity/3,capacity-tokens(query)-640)) : 1650)

        let rawHistory = voiceTurns ?? (selected == nil ? (thread?.turns ?? []).dropLast(voice ? 0 : 1) : [])
        let history = Array(rawHistory.suffix(48)).filter {
            $0.failed != true && !$0.content.isEmpty && (route.privateInference || ($0.deviceOnly != true && $0.replyTo?.local != true))
        }
        let analysis = ConversationalTurnAnalyzer.analyze(query:query,historyTurns:history,voice:voice,now:now)

        var blocks:[Block] = []
        func add(_ section:Section,_ source:String,_ priority:Int,_ fields:[String:String]) {
            let clean = fields.filter { !$0.value.isEmpty }
            if !clean.isEmpty { blocks.append(.init(section:section,source:source,priority:priority,data:clean)) }
        }
        let rawName = selected?.name ?? profile.name
        let safeName = literal(String(rawName.replacingOccurrences(of:"\n",with:" ").prefix(64)))
        let agent = selected?.id ?? profile.character.rawValue
        var identity = ["name":safeName]
        if selected == nil,let created = profile.createdAt { identity["created"] = created.ISO8601Format() }
        add(.identity,"dot.profile",100,identity)
        let style = selected == nil ? profile.personality : nil
        let raw = selected == nil ? profile.dna : selected?.dna
        let dna = DotGenome(raw)
        let signature = VoiceDNA(identity:agent,personality:style,genome:dna)
        var traits = ["tone":style?.tone.rawValue ?? "", "voice":signature.pair == 0 ? "Maple" : "Cedar",
                      "pace":String(format:"%.2f",signature.rate),
                      "pause":String(format:"%.2f",signature.pause),"emphasis":String(format:"%.2f",signature.emphasis)]
        if let style {
            traits["detail"] = String(style.detail)
            traits["expression"] = String(style.expressivity)
        }
        if let dna {
            for (i,key) in DotGenome.keys.enumerated() { traits[key] = String(dna[i]) }
            add(.personality,"dna.behavior",87,["preferences":dna.guidance(explicitStyle:style != nil)])
        }
        if let role = selected?.personality { traits["character"] = String(role.prefix(220)) }
        add(.personality,"dot.personality",98,traits)
        let last = history.compactMap(\.at).max().map { Date(timeIntervalSince1970:Double($0)/1000) }
        add(.temporal,"clock",99,clock(now,zone:zone,previous:last))
        var tools = [String]()
        if route == .apple && !voice { tools.append("arithmetic") }
        #if !targetEnvironment(simulator)
        if #available(iOS 27,*),route == .apple,hasImages { tools += ["OCR","barcode"] }
        #endif
        let modelLabel = model?.name ?? (route == .cloud && !hasImages ? "reason-1" : route.label)
        add(.environment,"model.route",97,["runtime":route.label,"model":modelLabel,
            "network":HybridRuntime.offline ? "offline" : "network path available",
            "tools":tools.isEmpty ? "none declared" : tools.joined(separator:",")])
        add(.agent,"runtime",96,["wake":reason,"mode":voice ? "speech" : "chat"])
        add(.user,"locale",89,["preferredLanguage":language])

        var boundaries = [String]()
        var relevantMemories = [String]()
        var loadedCompanion:CompanionProfile?
        var resolvedSkill:CompanionSkill?

        if let selected {
            let goal = String((selected.goal ?? "").prefix(200)).trimmingCharacters(in:.whitespacesAndNewlines)
            add(.agent,"dot.goal",88,["goal":goal])
            if !goal.isEmpty && analysis.shouldInjectMemory {
                relevantMemories.append("Active goal: \(goal)")
            }
            if route.privateInference,selected.tools?.contains("memory") == true {
                let topNote = String((selected.memory ?? "").prefix(220)).trimmingCharacters(in:.whitespacesAndNewlines)
                add(.memory,"dot.notes",78,["note":topNote])
                if !topNote.isEmpty && analysis.shouldInjectMemory { relevantMemories.append(topNote) }
                for note in (selected.memories ?? []).suffix(4) {
                    add(.memory,"dot.recall",68,["note":String(note.text.prefix(180)),"at":note.createdAt ?? ""])
                    if analysis.shouldInjectMemory {
                        let noteTokens = ConversationalTurnAnalyzer.extractTopicKeywords(note.text)
                        if !analysis.topicKeywords.isDisjoint(with:noteTokens) {
                            relevantMemories.append(String(note.text.prefix(160)))
                        }
                    }
                }
            }
            if analysis.shouldInjectMemory {
                for item in DotJournalPipeline.shared.contextEntries(dotId:selected.id,query:query,limit:2,allowPrivate:route.privateInference) {
                    add(.memory,"dot.journal."+item.kind.rawValue,66,["title":String(item.title.prefix(80)),"summary":String(item.summary.prefix(160)),"at":item.eventAt.ISO8601Format()])
                    relevantMemories.append("\(item.title): \(String(item.summary.prefix(120)))")
                }
            }
        } else if deviceOwner {
            let scope = CompanionRuntime.primary
            if route.privateInference, let p = try? CompanionProfile.load(scope), p.valid {
                loadedCompanion = p
                add(.relationship,"companion.profile",93,["role":p.role,"archetype":CompanionProfile.styles[p.archetype],
                    "approach":CompanionProfile.modes[p.archetype],"custom":p.role == "custom" ? p.custom : ""])
                let skill = CompanionSkill.resolve(p,query:query)
                resolvedSkill = skill
                add(.skill,"companion.registry",92,["enabled":p.skills.joined(separator:","),"active":skill?.rawValue ?? "",
                    "strategy":skill?.strategy ?? ""])
                if let recalled = try? CompanionJournal.context(scope,query:query,budget:1200,includeRecall:p.skills.contains("reflect"),dated:true) {
                    for line in recalled.split(separator:"\n") {
                        guard let fields = try? JSONDecoder().decode([String:String].self,from:Data(line.utf8)) else { continue }
                        let kind = fields["kind"] ?? "entry"
                        let text = fields["text"] ?? ""
                        let boundary = kind == "boundary"
                        add(boundary ? .relationship : .memory,"journal." + kind,boundary ? 94 : 81,fields)
                        if boundary && !text.isEmpty {
                            boundaries.append(String(text.prefix(120)))
                        } else if !text.isEmpty && analysis.shouldInjectMemory {
                            let entryTokens = ConversationalTurnAnalyzer.extractTopicKeywords(text)
                            if kind == "preference" || !analysis.topicKeywords.isDisjoint(with:entryTokens) {
                                relevantMemories.append(String(text.prefix(140)))
                            }
                        }
                    }
                }
            }
            if analysis.shouldInjectMemory {
                for item in DotJournalPipeline.shared.contextEntries(dotId:scope,query:query,limit:2,allowPrivate:route.privateInference) {
                    add(.memory,"dot.journal."+item.kind.rawValue,72,["title":String(item.title.prefix(80)),"summary":String(item.summary.prefix(160)),"at":item.eventAt.ISO8601Format()])
                    relevantMemories.append("\(item.title): \(String(item.summary.prefix(120)))")
                }
            }
        }
        if selected == nil {
            let pending = pendingCount ?? thread?.pendingDot.count ?? 0
            add(.conversation,"turns",85,["pending":String(pending),"recentTurns":String(history.count)])
            // Only extract older thread excerpts when intent explicitly calls for past recall or substantive topical continuity
            if analysis.shouldIncludeOlderExcerpts && !analysis.topicKeywords.isEmpty {
                let older = history.dropLast(6).filter { turn in
                    analysis.topicKeywords.contains { turn.content.localizedCaseInsensitiveContains(String($0)) }
                }.suffix(2)
                for turn in older {
                    let excerpt = String(turn.content.prefix(120))
                    add(.conversation,"thread.excerpt",42,["role":turn.role,"excerpt":excerpt,
                        "at":turn.at.map { Date(timeIntervalSince1970:Double($0)/1000).ISO8601Format() } ?? ""])
                    relevantMemories.append("Earlier (\(turn.role)): \(excerpt)")
                }
            }
            for line in rules.split(separator:"\n").prefix(24) {
                if line.hasPrefix("Personality preferences (numeric traits") { continue }
                add(.user,"workspace.preferences",80,["preference":String(line.prefix(420))])
            }
        }

        let packedTelemetry = pack(blocks,budget:budget)
        let naturalInstructions = NaturalConversationEngine.composeInstructions(.init(
            route:route,
            tier:tier,
            dotName:safeName,
            characterRole:selected?.personality,
            style:style,
            genome:dna,
            companion:loadedCompanion,
            companionSkill:resolvedSkill,
            boundaries:boundaries,
            relevantMemories:relevantMemories,
            workspaceRules:rules,
            query:query,
            language:language,
            voice:voice,
            effort:effort,
            now:now,
            lastContact:last,
            zone:zone,
            analysis:analysis,
            servingModelLabel:route == .apple ? "Apple Foundation Models" : modelLabel
        ))
        let sampling = SamplingProfile.resolve(
            tier:tier,
            mode:voice ? "voice" : "chat",
            effort:effort,
            voice:voice,
            tone:style?.tone,
            intent:analysis.intent
        )
        let dialogueHistory = NaturalConversationEngine.selectDialogueHistory(
            turns:history,
            tier:tier,
            analysis:analysis,
            includePrivate:route.privateInference
        )

        let result = Result(
            instructions:naturalInstructions,
            included:packedTelemetry.included,
            omitted:packedTelemetry.omitted,
            estimate:tokens(naturalInstructions),
            tier:tier,
            sampling:sampling,
            analysis:analysis,
            dialogueHistory:dialogueHistory
        )
        #if DEBUG
        DotContextInspector.record(result)
        #endif
        return result
    }
}

#if DEBUG
/// Opt in from LLDB via DotContextInspector.enabled. No disk or OS log output.
@MainActor enum DotContextInspector {
    static var enabled = false { didSet { if !enabled { clear() } } }
    private(set) static var last:DotContext.Result?
    private(set) static var measuredInputTokens:Int?
    private(set) static var submittedInstructions:String?
    static func measured(_ submitted:String, tokens:Int, actual:String? = nil) {
        guard enabled, let last, submitted.hasPrefix(last.instructions), tokens > 0 else { return }
        measuredInputTokens = tokens
        submittedInstructions = actual ?? submitted
    }
    private static func clear() {
        last = nil
        submittedInstructions = nil
        measuredInputTokens = nil
    }
    private static var expiry:Task<Void,Never>?
    static func record(_ result:DotContext.Result) {
        guard enabled else { return }
        clear()
        last = result
        expiry?.cancel()
        expiry = Task {
            do { try await Task.sleep(for:.seconds(60)) } catch { return }
            clear()
        }
    }
}
#endif

/// One model response only. Never compare against a previous turn or user input.
/// A snapshot can end halfway through the second copy of an entire paragraph.
/// Hold just that ambiguous suffix until it diverges or the response ends.
enum DotOutput {
    private static let controlLeakRegex = try! NSRegularExpression(
        pattern: #"(?is)<(?:think|thought)\b[^>]*>.*?(?:</(?:think|thought)>|\z)|<(?:\||/?)(?:im_start|im_end|end_of_turn|start_of_turn|eot_id)[^>]*>"#
    )
    private static let schemaLineRegex = try! NSRegularExpression(
        pattern: #"(?im)^(?:identity|personality|temporal|user|relationship|memory|environment|skill|agent|conversation)\.v1\s+\{.*\}\s*(?:\n|$)"#
    )
    private static let breaks = try! NSRegularExpression(pattern:#"[。！？!?]+|\.+(?=\s|$)|\n+"#)

    static func scrubControlLeaks(_ raw: String) -> String {
        var cleaned = raw
        for regex in [controlLeakRegex, schemaLineRegex] {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func text(_ raw:String, final:Bool = true) -> String {
        let value = scrubControlLeaks(raw)
        guard !value.isEmpty, !value.contains("`") else { return value }
        let ns = value as NSString
        var lines = [(source:String,key:String)]()
        var offset = 0
        func add(_ end:Int) {
            let source = ns.substring(with:NSRange(location:offset,length:end-offset))
            let key = source.trimmingCharacters(in:.whitespacesAndNewlines)
            if !key.isEmpty { lines.append((source,key)); offset = end }
        }
        for hit in breaks.matches(in:value,range:NSRange(location:0,length:ns.length)) { add(NSMaxRange(hit.range)) }
        add(ns.length)
        var output = [(source:String,key:String)]()
        var i = 0
        while i < lines.count {
            let remaining = lines.count-i
            var skip = 0
            for j in output.indices.reversed().prefix(128) {
                let length = output.count-j
                guard lines[i].key == output[j].key || (!final && remaining == 1 && output[j].key.hasPrefix(lines[i].key)) else { continue }
                let n = min(length,remaining)
                guard (0..<n).allSatisfy({ k in
                    let a = output[j+k].key, b = lines[i+k].key
                    return a == b || (!final && k == remaining-1 && a.hasPrefix(b))
                }) else { continue }
                if length <= remaining || !final { skip = n; break }
            }
            if skip > 0 { i += skip }
            else { output.append(lines[i]); i += 1 }
        }
        var text = output.map(\.source).joined().trimmingCharacters(in:.whitespacesAndNewlines)
        // Some small models omit sentence separators entirely.
        if output.count == 1, text.utf8.count >= 8 {
            let half = text.index(text.startIndex,offsetBy:text.count/2)
            let left = text[..<half].trimmingCharacters(in:.whitespaces)
            if left.count >= 4 && left == text[half...].trimmingCharacters(in:.whitespaces) { text = left }
        }
        return text
    }
}
