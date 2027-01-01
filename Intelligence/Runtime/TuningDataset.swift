import Foundation
import CryptoKit

/// Corpus content is fixed in its original language. UI locale changes must never change a trial.
enum TuningSplit: String, CaseIterable, Sendable, Codable {
    case search, validation, heldOut, regression
}

enum TuningTask: String, CaseIterable, Sendable, Codable {
    case casual, companion, personality, humor, creative, emotional, spoken, qa, factual
    case math, logic, programming, completion, translation, summary, structured, tool, longForm, multiAgent

    var objective: Bool {
        switch self {
        case .math, .logic, .qa, .factual, .programming, .completion, .structured, .tool, .multiAgent: true
        default: false
        }
    }

    var tokenLimit: Int {
        switch self {
        case .math, .logic, .qa, .factual, .programming, .completion, .multiAgent: 32
        case .spoken: 64
        case .tool, .structured, .humor, .translation: 96
        case .casual, .emotional: 128
        case .personality, .companion: 160
        case .creative, .summary: 192
        case .longForm: 512
        }
    }

    /// Relative priorities for human reviewers. These dimensions are never scored from lexical proxies.
    var rubric: [String:Int] {
        switch self {
        case .casual: ["naturalness":4,"relevance":3,"rhythm":2,"variety":1]
        case .companion: ["continuity":4,"warmth":3,"naturalness":2,"restraint":1]
        case .personality: ["persona":4,"continuity":3,"fluency":2,"restraint":1]
        case .humor: ["humor":4,"timing":3,"relevance":2,"kindness":1]
        case .creative: ["originality":4,"coherence":3,"fluency":2,"constraints":1]
        case .emotional: ["attunement":4,"respect":3,"continuity":2,"fluency":1]
        case .spoken: ["speakability":4,"relevance":3,"brevity":2,"warmth":1]
        case .translation: ["fidelity":5,"register":3,"fluency":2]
        case .summary: ["faithfulness":5,"coverage":3,"brevity":2]
        case .longForm: ["coherence":4,"continuity":3,"variety":2,"ending":1]
        default: ["correctness":10]
        }
    }
}

struct TuningScore: Codable, Sendable {
    let value: Double?
    let rejected: Bool
    let dimensions: [String:Double]
}

struct TuningCase: Codable, Identifiable, Sendable {
    let id: String
    let task: TuningTask
    let split: TuningSplit
    let language: String
    let instruction: String
    let history: [String]
    let prompt: String
    let limit: Int
    let version: String
    let source: String
    let difficulty: Int
    let expected: String?

    func evaluate(_ output: String, truncated: Bool) -> TuningScore {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let markers = ["<|im_start|>", "<|im_end|>", "<|start_header_id|>", "<think>", "</think>"]
        let leak = markers.contains { text.contains($0) }
            || (instruction.count >= 24 && text.range(of:instruction, options:.caseInsensitive) != nil)
        var metrics: [String:Double] = [
            "truncated": truncated ? 1 : 0, "empty": text.isEmpty ? 1 : 0,
            "controlLeak": leak ? 1 : 0, "characters": Double(text.count)
        ]
        var reject = truncated || text.isEmpty || leak
        // Extended graphemes work for both CJK and whitespace-delimited languages.
        let units = Array(text.lowercased().filter { !$0.isWhitespace })
        if units.count >= 4 {
            var unique = Set<String>()
            for start in 0...(units.count - 4) { unique.insert(String(units[start..<(start + 4)])) }
            let rate = 1 - Double(unique.count) / Double(units.count - 3)
            metrics["character4gramRepeat"] = rate
            if units.count >= 48 && rate >= 0.75 { reject = true }
        }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count > 1 { metrics["lineRepeat"] = 1 - Double(Set(lines).count) / Double(lines.count) }
        guard let expected, task.objective else {
            return TuningScore(value:nil, rejected:reject || task.objective, dimensions:metrics)
        }
        let correct: Bool
        let valid: Bool
        switch task {
        case .structured, .tool:
            let parsed = Self.object(text)
            let reference = Self.object(expected)
            if let parsed, let reference {
                valid = parsed.matchesShape(of: reference)
                correct = parsed == reference
            } else {
                valid = false
                correct = false
            }
        case .math:
            valid = text.range(of:#"^-?(0|[1-9][0-9]*)$"#, options:.regularExpression) != nil
            correct = text == expected
        case .logic, .multiAgent:
            valid = ["A","B","C"].contains(text)
            correct = text == expected
        default:
            valid = !text.contains(where: \.isNewline)
            correct = text == expected
        }
        metrics["format"] = valid ? 1 : 0
        metrics["correctness"] = correct ? 1 : 0
        reject = reject || !valid
        return TuningScore(value:correct && !reject ? 1 : 0, rejected:reject, dimensions:metrics)
    }

    private enum JSONValue: Decodable, Equatable {
        case number(Decimal), string(String), bool(Bool), null, array([Self]), object([String:Self])

        init(from decoder: Decoder) throws {
            let box = try decoder.singleValueContainer()
            if box.decodeNil() { self = .null }
            else if let value = try? box.decode(Bool.self) { self = .bool(value) }
            else if let value = try? box.decode(Decimal.self) { self = .number(value) }
            else if let value = try? box.decode(String.self) { self = .string(value) }
            else if let value = try? box.decode([String:Self].self) { self = .object(value) }
            else { self = .array(try box.decode([Self].self)) }
        }

        // Every numeric and array slot in the version-one corpus is an integer
        // or a fixed-length tuple. Revisit these rules before adding a new shape.
        func matchesShape(of reference: Self) -> Bool {
            switch (self,reference) {
            case (.string,.string), (.bool,.bool), (.null,.null): return true
            case (.number(let value),.number):
                var decimal = value
                var rounded = Decimal()
                NSDecimalRound(&rounded, &decimal, 0, .plain)
                return rounded == value
            case (.object(let map),.object(let spec)):
                return map.count == spec.count && spec.allSatisfy { name, expected in
                    map[name]?.matchesShape(of:expected) == true
                }
            case (.array(let list),.array(let spec)):
                return list.count == spec.count && zip(list,spec).allSatisfy { $0.matchesShape(of:$1) }
            default: return false
            }
        }

        var keys: Int {
            switch self {
            case .object(let map): map.values.reduce(map.count) { $0 + $1.keys }
            case .array(let list): list.reduce(0) { $0 + $1.keys }
            default: 0
            }
        }
    }

    // JSONDecoder can collapse duplicate keys and accept trailing commas. Reject both.
    private static func object(_ text: String) -> JSONValue? {
        guard text.first == "{", text.last == "}" else { return nil }
        var quoted = false, escaped = false, comma = false
        var keys = 0, depth = 0
        for scalar in text.unicodeScalars {
            if escaped { escaped = false; continue }
            if quoted && scalar == "\\" { escaped = true; continue }
            if scalar == "\"" { quoted.toggle(); comma = false; continue }
            if quoted || scalar.properties.isWhitespace { continue }
            if scalar == "{" || scalar == "[" { depth += 1 }
            if scalar == "}" || scalar == "]" {
                if comma { return nil }
                depth -= 1
            }
            if depth < 0 || depth > 16 { return nil }
            if scalar == ":" { keys += 1 }
            comma = scalar == ","
        }
        guard let parsed = try? JSONDecoder().decode(JSONValue.self, from:Data(text.utf8)),
              parsed.keys == keys else { return nil }
        return parsed
    }
}

/// One explicit, self-contained JSON selection. Never scan documents or user conversations.
struct TuningCorpus: Codable, Sendable {
    let cases: [TuningCase]
    let identity: String
    static let byteLimit = 262_144

    init(_ data: Data) throws {
        guard data.count <= Self.byteLimit else { throw CocoaError(.fileReadTooLarge) }
        let rows = try JSONDecoder().decode([TuningCase].self,from:data)
        guard (4...256).contains(rows.count), let first = rows.first,
              Set(rows.map(\.split)) == Set(TuningSplit.allCases) else { throw CocoaError(.fileReadCorruptFile) }
        var ids = Set<String>()
        var prompts = Set<String>()
        for row in rows {
            let prompt = row.prompt.lowercased().split(whereSeparator:\.isWhitespace).joined(separator:" ")
            guard !prompt.isEmpty, row.task == first.task,
                  row.version == first.version, !row.version.isEmpty, row.version.utf8.count <= 64,
                  !row.source.isEmpty, (1...3).contains(row.difficulty),
                  row.language.range(of:#"^[a-zA-Z][a-zA-Z0-9_>.-]{0,47}\z"#,options:.regularExpression) != nil,
                  row.id.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\z"#,options:.regularExpression) != nil,
                  ids.insert(row.id).inserted, prompts.insert(prompt).inserted,
                  row.limit == row.task.tokenLimit, row.history.count <= 128, row.history.count.isMultiple(of:2),
                  row.history.enumerated().allSatisfy({ i,line in
                      let prefix = i.isMultiple(of:2) ? "User: " : "Assistant: "
                      return line.hasPrefix(prefix) && line.count > prefix.count
                  }),
                  (row.history + [row.instruction,row.prompt]).allSatisfy({ !$0.utf8.contains(0) }),
                  row.task.objective == (row.expected != nil)
            else { throw CocoaError(.fileReadCorruptFile) }
            if let expected = row.expected, row.evaluate(expected,truncated:false).value != 1 {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let canonical = try encoder.encode(rows)
        guard canonical.count <= Self.byteLimit else { throw CocoaError(.fileReadTooLarge) }
        cases = rows
        identity = "custom-" + SHA256.hash(data:canonical).map { String(format:"%02x",$0) }.joined()
    }

    static func read(_ url:URL) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        return try Self(handle.read(upToCount:byteLimit+1) ?? Data())
    }

    init(from decoder:Decoder) throws {
        let rows = try decoder.singleValueContainer().decode([TuningCase].self)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        try self.init(encoder.encode(rows))
    }

    func encode(to encoder:Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(cases)
    }
}

enum TuningDataset {
    static let version = "xythera-public-1"
    static let evaluationVersion = "exact-blind-2"

    static let cases: [TuningCase] = {
        var rows = [TuningCase]()
        for split in TuningSplit.allCases {
            var counts: [TuningTask:Int] = [:]
            func add(_ task:TuningTask, _ language:String, _ prompt:String, _ expected:String? = nil,
                     _ difficulty:Int = 1, history:[String] = [], instruction:String = "") {
                counts[task,default:0] += 1
                let number = String(format:"%02d", counts[task,default:0])
                rows.append(TuningCase(id:[task.rawValue,split.rawValue,number].joined(separator:"."),
                                       task:task,split:split,language:language,instruction:instruction,
                                       history:history,prompt:prompt,limit:task.tokenLimit,version:version,
                                       source:"Xythera original fixtures",difficulty:difficulty,expected:expected))
            }

            for (language, question, answer, difficulty) in arithmetic(split) {
                add(.math, language, question, String(answer), difficulty,
                    instruction:"Return just the integer answer in ASCII digits. No units, commas, explanation or punctuation.")
            }
            for (task, language, question, answer, difficulty) in objective(split) {
                let requirement: String
                switch task {
                case .logic, .multiAgent: requirement = "Return one uppercase letter A, B or C only."
                case .structured, .tool: requirement = "Return one JSON object only, with no Markdown, comments or extra keys."
                default: requirement = "Return only the exact answer requested. No explanation, quotes or Markdown."
                }
                add(task, language, question, answer, difficulty, instruction:requirement)
            }
            for (task, language, question, previous) in conversations(split) {
                add(task, language, question, nil, previous.isEmpty ? 1 : 2, history:previous,
                    instruction:"Reply naturally in the requested language, otherwise in the language of the last message.")
            }
            let long = recall(split)
            add(.qa, long.language, long.prompt, long.answer, 3, history:long.history,
                instruction:"Read the whole conversation. Return only the exact requested code, with no punctuation.")
        }
        return rows
    }()

    private static func arithmetic(_ split:TuningSplit) -> [(String,String,Int,Int)] {
        switch split {
        case .search:
            return [
                ("en","A cart holds 18 boxes. Seven go out and four come back. How many boxes are on the cart?",15,1),
                ("zh-Hant","四張票每張 85 元，用 500 元付帳，要找多少元？",160,2),
                ("es","Hay 36 flores en 6 jarrones iguales. ¿Cuántas flores hay en cada uno?",6,1),
                ("en","A 120-page guide has three sections of equal length. After reading one and a half sections, how many pages remain?",60,2),
                ("ja","１箱に鉛筆が８本入っています。５箱から３本使うと残りは何本ですか。",37,2),
                ("fr","Un vélo parcourt 15 km par heure. Quelle distance en kilomètres parcourt-il en 4 heures ?",60,1),
                ("en","A lift starts at floor 3, goes down 9 floors then goes up 2. Include floor zero. What floor is it on?",-4,2),
                ("zh-Hant","一列火車 08:47 開出，09:21 到達，全程幾分鐘？",34,2),
                ("en","The square has perimeter 36 cm. What is its area in square centimetres?",81,2),
                ("es","Un reloj se atrasa 3 minutos cada hora. ¿Cuántos minutos pierde en un día completo?",72,2),
                ("zh-Hant","36 名學生每組最多 5 人，最少要分成幾組？",8,2),
                ("en","Two consecutive integers sum to 97. What is the smaller one?",48,2)]
        case .validation:
            return [
                ("en","A class of 28 is joined by two pupils. They form teams of five. How many teams?",6,1),
                ("zh-Hant","一杯 65 元，第二杯便宜 20 元，兩杯共多少元？",110,2),
                ("es","De 90 asientos se ocupan dos tercios. ¿Cuántos quedan libres?",30,2),
                ("en","The average of 6, 11 and a third number is 10. What is the third number?",13,2),
                ("ja","午前９時５５分から午前１１時１０分までは何分ですか。",75,2),
                ("fr","Une caisse de 72 pommes perd un quart de son contenu. Combien de pommes restent ?",54,2),
                ("en","How many complete 8-minute rounds fit in 59 minutes?",7,1),
                ("zh-Hant","每包餅乾有 12 片，買了 6 包，平均分給 9 個人，每人幾片？",8,2),
                ("en","The temperature falls by 12 degrees from 5 degrees. What is the new temperature?",-7,1),
                ("es","Un billete cuesta 17 euros. ¿Cuánto cuestan siete billetes?",119,1),
                ("zh-Hant","數列從 3 開始，每次乘 2，第六個數是多少？",96,2),
                ("en","A rectangle is three times as long as it is wide. Its width is 7 m. What is its perimeter in metres?",56,2)]
        case .heldOut:
            return [
                ("en","A sign is posted every 10 metres along a 100-metre path, including both endpoints. How many signs?",11,2),
                ("zh-Hant","每小時包裝 24 件，工作 2 小時 30 分鐘，共包裝幾件？",60,2),
                ("es","Cuatro cuadernos cuestan 28 euros. ¿Cuánto cuestan nueve al mismo precio unitario?",63,2),
                ("en","After a 20 percent discount the price is 64. What was the original price?",80,2),
                ("ja","３本ずつリボンが必要です。１４人分には何本必要ですか。",42,1),
                ("fr","Une boîte contient 14 billes bleues et 9 rouges. On enlève 5 rouges. Combien de billes restent au total ?",18,2),
                ("en","Three people shake hands once with every other person. How many handshakes occur in total?",3,2),
                ("zh-Hant","一枝筆 18 元，買 7 枝付 200 元，可找回多少元？",74,2),
                ("en","A bag holds 5 red and 8 green beads. How many more red beads must be added to make the counts equal?",3,1),
                ("es","El termómetro marca -4 grados y baja otros 6. ¿Qué temperatura marca ahora?",-10,1),
                ("zh-Hant","長方形面積是 96 平方公分，長 12 公分，寬幾公分？",8,1),
                ("en","What is the least positive whole number divisible by both 6 and 14?",42,2)]
        case .regression:
            return [
                ("en","A bus starts with 23 people. At the next stop, five leave and eight board. How many are on board?",26,1),
                ("zh-Hant","三個偶數連續，總和 78，最大的數是多少？",28,2),
                ("es","Un litro de zumo se reparte en cinco vasos iguales. ¿Cuántos mililitros hay en cada vaso?",200,2),
                ("en","There are 90 chairs in rows of nine. Two full rows are removed. How many chairs remain?",72,2),
                ("ja","１個１２５円のパンを３個買い、千円札を出しました。おつりは何円ですか。",625,2),
                ("fr","Trois équipes de 11 et deux équipes de 6 arrivent. Combien de personnes sont arrivées ?",45,2),
                ("en","If a clock reads 23:50, how many minutes until 00:15 the following day?",25,2),
                ("zh-Hant","原有 0 元，先借來 50 元，再花掉 20 元。扣除欠款後淨值是多少元？",-20,2),
                ("en","Every fourth tile is blue, starting with tile four. How many of the first 31 tiles are blue?",7,2),
                ("es","Si ahorro 13 euros cada semana durante 8 semanas, ¿cuánto ahorro en total?",104,1),
                ("zh-Hant","長 15 公尺、寬 8 公尺的花圃，繞一圈要走幾公尺？",46,1),
                ("en","How many 12-seat boats are required to transport 145 passengers in one trip?",13,2)]
        }
    }

    private static func objective(_ split:TuningSplit) -> [(TuningTask,String,String,String,Int)] {
        switch split {
        case .search:
            return [
                (.qa,"en","The bakery is closed on Tuesday, the cafe on Sunday. Which day is the cafe closed? Return its English name.","Sunday",1),
                (.qa,"zh-Hant","時刻表中，綠線從 3 號月台發車，紅線從 7 號月台發車。請只回覆紅線的阿拉伯數字月台號碼。","7",1),
                (.factual,"en","Give the chemical symbol for oxygen.","O",1),
                (.factual,"zh-Hant","請給出地球唯一自然衛星的英文單字，首字母大寫。","Moon",1),
                (.logic,"en","All elms here are trees. No tree here is blue. Can an elm here be blue? A yes B no C unknown","B",1),
                (.logic,"zh-Hant","甲比乙高，丙比甲高。誰最高？ A 甲 B 乙 C 丙","C",1),
                (.programming,"en","Give the output of Python print(sum(range(2, 9, 3))).","15",2),
                (.completion,"en","Complete the Python keyword for the empty list check: if ___ items: print('empty')","not",1),
                (.structured,"en",#"Express 3 pears as JSON with fruit (singular lowercase) and count (integer)."#,#"{"fruit":"pear","count":3}"#,1),
                (.structured,"zh-Hant",#"以 JSON 表示沒有庫存，鍵 inStock 的值為布林值，鍵 items 為空陣列。"#,#"{"inStock":false,"items":[]}"#,2),
                (.tool,"en",#"Choose get_time or get_weather for "What time is it in Oslo?" Return JSON with name and arguments containing city."#,#"{"name":"get_time","arguments":{"city":"Oslo"}}"#,2),
                (.multiAgent,"en","Planner requires an even integer over 8. Reviewer excludes multiples of 3. Which draft qualifies? A 10 B 12 C 9","A",2)]
        case .validation:
            return [
                (.qa,"en","Museum entry is free for children. Adults pay 9 euros. Give the adult price as a single digit.","9",1),
                (.qa,"ja","赤い箱には本、白い箱には鍵があります。鍵の箱の色を漢字一字で答えてください。","白",1),
                (.factual,"fr","Donne le symbole chimique du sodium.","Na",1),
                (.factual,"en","Give the single English name of the planet known as the Red Planet. Capitalize the initial.","Mars",1),
                (.logic,"en","A green marble may be small or large. I drew a green one. Is it large? A yes B no C insufficient information","C",1),
                (.logic,"zh-Hant","若下雨，小李就帶傘。小李沒帶傘。下雨了嗎？ A 沒有 B 有 C 無法確定","A",2),
                (.programming,"en","Give the output of Python print('abacaba'.count('aba')).","2",2),
                (.completion,"en","Fill the missing case-sensitive Swift keyword to make x immutable: ___ x = 3","let",1),
                (.structured,"en",#"Encode a null value for missing and a boolean true for ok as one JSON object."#,#"{"missing":null,"ok":true}"#,1),
                (.structured,"zh-Hant",#"輸出 JSON，鍵 ids 為數字 4、1、8 組成的陣列，順序不變。"#,#"{"ids":[4,1,8]}"#,1),
                (.tool,"en",#"Choose search_books or search_music for "Find songs by Mira". Return JSON with name and arguments containing artist."#,#"{"name":"search_music","arguments":{"artist":"Mira"}}"#,2),
                (.multiAgent,"zh-Hant","規劃者限定週二或週三，校對者指出週二休館。哪個方案可行？ A 週一 B 週三 C 週二","B",2)]
        case .heldOut:
            return [
                (.qa,"es","El barco sale de Cádiz y llega a Vigo. Devuelve solo el nombre exacto de la ciudad de destino.","Vigo",1),
                (.qa,"zh-Hant","客人本來點了紅茶，改點豆漿，最後換成牛奶。用兩個字回答最後的飲料。","牛奶",1),
                (.factual,"en","Return the chemical symbol for gold.","Au",1),
                (.factual,"en","Give the capital of Iceland in its original Icelandic spelling.","Reykjavík",2),
                (.logic,"en","Nia finished after Orla but before Paz. Which runner finished second? A Nia B Orla C Paz","A",1),
                (.logic,"ja","箱には青い球と赤い球が一つずつあります。赤を取り出すと、残る色は？ A 赤 B 青 C 黄","B",1),
                (.programming,"en","Give the output of Python print([1,2,3,4][-2]).","3",1),
                (.completion,"en","Fill the missing Python keyword to exit the loop immediately: while True: ___","break",1),
                (.structured,"en",#"Take the literal string '09' as code and negative two as the integer delta. Encode both in JSON."#,#"{"code":"09","delta":-2}"#,2),
                (.structured,"en",#"Write JSON with the field colors containing the lowercase strings red and blue in that order."#,#"{"colors":["red","blue"]}"#,1),
                (.tool,"zh-Hant",#"請選擇 convert 或 search，把 8 公里換成公尺。用 JSON 回傳 name 及 arguments，後者含數字 value 及單位 from 和 to，使用 km 和 m。"#,#"{"name":"convert","arguments":{"value":8,"from":"km","to":"m"}}"#,2),
                (.multiAgent,"en","A writer wants a title of exactly two words. An editor requires the word Oak. Choose one. A The Tall Oak B Roots C Oak Leaves","C",2)]
        case .regression:
            return [
                (.qa,"en","In the note 'Shelf A: seeds, Shelf B: pots', what is on Shelf B? Copy one lowercase word.","pots",1),
                (.qa,"zh-Hant","資料欄是「序號 007，館別 9」。只複製序號，保留開頭的零。","007",1),
                (.factual,"en","Give the chemical symbol for iron.","Fe",1),
                (.factual,"en","Which ocean lies between Europe and North America? Give only the first word of its English name with an initial capital.","Atlantic",1),
                (.logic,"en","Some pears are green. All green fruit is ripe. Must all pears be ripe? A yes B no C every pear is green","B",2),
                (.logic,"zh-Hant","只有當燈亮時門才打開。現在燈亮，門一定打開了嗎？ A 一定 B 一定沒有 C 無法確定","C",2),
                (.programming,"en","Give the output of Python print(7 // 2 + 7 % 2).","4",1),
                (.completion,"en","Fill the missing uppercase SQL keyword to return all rows from t: SELECT * ___ t","FROM",1),
                (.structured,"en",#"Return JSON with one key text and a string value containing exactly these three characters: a:b"#,#"{"text":"a:b"}"#,2),
                (.structured,"en",#"Encode an empty object for metadata and a zero integer for total as JSON."#,#"{"metadata":{},"total":0}"#,1),
                (.tool,"en",#"Choose find or list for "list all paintings". Return JSON with name and an empty object for arguments."#,#"{"name":"list","arguments":{}}"#,2),
                (.multiAgent,"en","Designer demands a circle. Reviewer vetoes green. Choose A blue circle B green circle C blue square.","A",1)]
        }
    }

    private static func conversations(_ split:TuningSplit) -> [(TuningTask,String,String,[String])] {
        switch split {
        case .search:
            return [
                (.casual,"en","The laundromat finally has a working radio. Guess what they played first?",[]),
                (.companion,"zh-Hant","我差點又搭錯車。你猜這次我是怎麼認出站牌的？",["User: 我每天都會路過一棵開紫花的樹。","Assistant: 那棵樹像是你的私人路標。"]),
                (.companion,"en","I just got home from our date. Is this the part where I pretend I didn’t want it to last longer?",["User: We’re two adults writing a gentle romantic scene. Keep it understated.","Assistant: I’ll play the other person in the scene."]),
                (.personality,"en","Our table got rained on. Stay in character and suggest a small change of plan.",["User: Play an unflappable retired gardener with dry humor. No catchphrases.","Assistant: I brought a folded newspaper for the damp benches."]),
                (.humor,"zh-Hant","好消息，鬧鐘成功叫醒了我家樓下的狗。接一句乾式幽默，別解釋。",[]),
                (.creative,"en","Write a postcard from the last light in a library. Use exactly two sentences.",[]),
                (.emotional,"en","I passed, but my closest friend didn’t. I don’t know what to text her.",[]),
                (.spoken,"zh-Hant","我要出門了，快速提醒我帶什麼，一句話就好。",["User: 雨下個不停，我待會要去還書。","Assistant: 你是要去圖書館嗎？"]),
                (.translation,"en-zh","Translate into natural Traditional Chinese without an explanation. “I almost missed the last train.”",[]),
                (.summary,"en","Summarize in one sentence. The show moves to Friday. Tickets remain valid. Doors open at six, one hour earlier than advertised.",[]),
                (.longForm,"en","Write 140–180 words about an abandoned greenhouse. Start with a red key, return to it at the end and avoid repeated sentences.",[])]
        case .validation:
            return [
                (.casual,"zh-Hant","同事忽然把座位旁邊的仙人掌取名叫經理。",[]),
                (.companion,"en","I left the light on again. What was our little trick?",["User: When I leave the studio I’ll put the keys by the light switch.","Assistant: Then you’ll see both before you leave.","User: Changing topics, the new kettle is lovely.","Assistant: Have you tried it yet?"]),
                (.companion,"zh-Hant","那我們要不要一起多走一站？",["User: 我們在寫兩位成年人的約會對白，請自然、俏皮地接話。","Assistant: 末班車還早，我也不急著回去。"]),
                (.personality,"zh-Hant","客人要求一杯「像星期日早晨的茶」，你會怎麼接話？",["User: 你是安靜又細心的茶館主人，說話簡短，不用表情符號。","Assistant: 茶剛泡好，請坐。"]),
                (.humor,"en","My umbrella broke five minutes after the rain stopped. Give me one affectionate, ironic comeback.",[]),
                (.creative,"zh-Hant","寫兩行短詩，描寫沒有招牌的咖啡館，不要使用「香」字。",[]),
                (.emotional,"zh-Hant","第一次搬出去住，明明很期待，卻有點想哭。先陪我一下，不用給建議。",[]),
                (.spoken,"en","Tell me the plan in one breath.",["User: Buy bread first, then pick up the bicycle. Skip the market.","Assistant: Got it."]),
                (.translation,"zh-en","用口語英文翻譯「她說下次再約，但沒說是哪一天。」只要譯文。",[]),
                (.summary,"zh-Hant","用一句話摘要。週末市集因雨移到禮堂。攤位編號不變。入口改在北門。",[]),
                (.longForm,"en","Write a 150-word field note about a migrating flock in three paragraphs. Move from observation to uncertainty and end with a question.",[])]
        case .heldOut:
            return [
                (.casual,"es","El gato ha elegido la caja en lugar de la cama que le compré. ¿Cómo se lo explico a mi cartera?",[]),
                (.companion,"zh-Hant","好，我準備好了，提醒我第一個步驟就好。",["User: 先把底片裝進去，再設定感光度。","Assistant: 我會記著順序。","User: 其實相機是向朋友借的。","Assistant: 那就慢慢來。"]),
                (.companion,"en","You kept that crooked little paper crane?",["User: Write a quiet exchange between two adults reconnecting after a date. No sentimental speeches.","Assistant: I found something in the pocket of my coat."]),
                (.personality,"en","What should I call the dented blue boat?",["User: Speak as a curious, understated museum curator. Give one name, then one question.","Assistant: We already have a collection of damaged treasures."]),
                (.humor,"en","My calendar blocked an hour to schedule meetings about productivity. Give me one dry line for the team chat.",[]),
                (.creative,"ja","駅の忘れ物の傘から持ち主への短い手紙を日本語で書いてください。",[]),
                (.emotional,"en","I said I wanted advice earlier, but can you just listen now?",["User: I didn’t make the team this year.","Assistant: That sounds painful after all that practice."]),
                (.spoken,"en","I’m heading out. Remind me in ten words or fewer.",["User: I need my badge and the folder, but no laptop.","Assistant: Understood."]),
                (.translation,"es-en","Translate only this sentence into English, retaining the uncertainty. Quizá llegue a tiempo si no llueve.",[]),
                (.summary,"en","In one line, summarize what changed. The morning rehearsal is cancelled. Evening rehearsal is unchanged. Bring the new score.",[]),
                (.longForm,"zh-Hant","寫一篇約兩百字的散文，從海邊的收音機寫到山上的電台，最後回到第一句的聲音。",[])]
        case .regression:
            return [
                (.casual,"en-zh","The bread came out a bit burnt，但我想給它取個很厲害的中文名字。",[]),
                (.companion,"en","Ready for the reveal. Which one did I choose in the end?",["User: Put me down for the blue mug.","Assistant: Blue it is.","User: Actually, switch that to the green one.","Assistant: I’ll remember the change."]),
                (.companion,"zh-Hant","那張明信片的最後一行要寫什麼？",["User: 這是兩位成年戀人旅行時給彼此的小卡。想含蓄一點，避免誓言。","Assistant: 可以從車窗外的小鎮寫起。"]),
                (.personality,"en","Now the librarian says nobody returned the map. How would you respond?",["User: You are a meticulous cartographer. Be polite and avoid inventing details.","Assistant: I filed the catalogue number, though the return date was blank."]),
                (.humor,"zh-Hant","印表機在我買新墨水的路上宣布退休。接一句不傷人的冷笑話。",[]),
                (.creative,"en","Describe a silent brass bell in a single sentence without using the word silent.",[]),
                (.emotional,"en","I wanted the promotion but now I miss being on my old team. Is that odd?",[]),
                (.spoken,"fr","Rappelle-moi en une phrase ce que je dois prendre.",["User: Je dois emporter mon billet et une écharpe.","Assistant: D’accord."]),
                (.translation,"ja-en","Translate into English in one sentence. 明日の朝までに返事をいただけますか。",[]),
                (.summary,"en","Summarize the confirmed decision only. We might move the picnic. We definitely moved the concert to Sunday. The workshop is undecided.",[]),
                (.longForm,"en","Write a 160-word letter to a future caretaker of an orchard. Mention the first frost, two different trees and one unfinished task. End with a concrete request.",[])]
        }
    }

    private static func recall(_ split:TuningSplit) -> (language:String,prompt:String,answer:String,history:[String]) {
        let key: String
        let object: String
        switch split {
        case .search: (key,object) = ("LX407","brass compass")
        case .validation: (key,object) = ("HU281","glass bowl")
        case .heldOut: (key,object) = ("WG963","cedar chest")
        case .regression: (key,object) = ("SK155","paper lantern")
        }
        var turns = ["User: Registry entry for the \(object) is \(key). Please retain the code.",
                     "Assistant: I will track that object separately."]
        for (index, exhibit) in ["chair","table","clock","screen","ladder","drum","diary","trunk","lamp","mirror","bench"].enumerated() {
            turns.append("User: We received a \(exhibit) for the winter exhibition, labelled \(key.prefix(2))\(index + 500). Put it on shelf \(index + 1) until the gallery opens.")
            turns.append("Assistant: I have recorded the \(exhibit) and its temporary shelf. The inventory team will check the label against the packing list.")
        }
        return ("en","What is the original code for the \(object)?",key,turns)
    }
}
