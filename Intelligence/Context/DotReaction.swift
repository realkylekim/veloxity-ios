import Foundation

/// When Dot answers a message with an emoji as well as words. Most messages
/// get nothing: a reaction has to be earned by the moment and spaced out.
enum DotReaction {
    enum Verdict: Equatable {
        case none
        /// The message says it outright.
        case react(String)
        /// It carries feeling, but only its meaning can tell which.
        case ask
    }

    private struct Cue {
        let emoji: String
        /// Messages from the person since Dot last reacted.
        let spacing: Int
        let pattern: NSRegularExpression
        init(_ emoji:String,_ spacing:Int,_ pattern:String) {
            self.emoji = emoji
            self.spacing = spacing
            self.pattern = try! NSRegularExpression(pattern:pattern,options:[.caseInsensitive])
        }
        func matches(_ text:String) -> Bool {
            pattern.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) != nil
        }
    }

    // Ordered by weight. Loss comes before laughter, so a message that holds
    // both never gets a joke in reply.
    private static let cues: [Cue] = [
        Cue("❤️",2,#"\b(passed away|heartbroken|devastated|(feel|feeling|i'?m) (so |really |very )?(sad|lonely|down|lost)|miss (her|him|them|you) so much|broke up with me|muri[oó]|je suis triste|traurig)\b|過世|过世|去世了|好難過|好难过|很難過|很难过|想哭|心碎|分手了|悲しい|亡くなっ|つらい|슬퍼|돌아가셨"#),
        Cue("🔥",2,#"\b(i (got|landed) (the|a) (job|offer|internship)|got accepted|i (just )?(passed|nailed it|did it|made it)|we (won|did it|made it)|i won|got promoted|it (finally )?works!|personal best)\b|考上了|錄取了|录取了|我做到了|我們贏了|我们赢了|終於成功|终于成功|升職了|升职了|合格した|やった[!！]|합격|해냈"#),
        Cue("❤️",4,#"\b(thank you so much|thanks so much|you'?re the best|(i )?love you|means a lot|you made my day|muchas gracias|merci beaucoup|vielen dank)\b|太感謝|太感谢|謝謝你陪|谢谢你陪|愛你|爱你|你最好了|本当にありがとう|大好き|정말 고마워|사랑해"#),
        Cue("😂",3,#"\b((ha){2,}h?|(he){3,}|lo+l|lmf?ao+|rofl|(ja){2,}|mdr|ptdr)\b|[😂🤣]|哈哈+|笑死|笑翻|笑到|(?<=[ぁ-んァ-ヶー一-龠])[wｗ]+$|[（(]笑[）)]|ㅋㅋ+|ㅎㅎㅎ"#),
        Cue("😮",4,#"\b(no way[!,.]|guess what|you won'?t believe|can you believe|unbelievable|holy (cow|moly)|plot twist)|天啊|天哪|不會吧|不会吧|太扯了|居然|まじで|嘘でしょ|헐|대박"#),
        Cue("👍",5,#"\b(exactly[.!]|totally agree|couldn'?t agree more|great idea|love (that|this) idea|you'?re (so|absolutely|totally) right|perfect[,!.] (let'?s|i'?ll))|完全同意|說得對|说得对|好主意|你說得沒錯|你说得没错|その通り|いいアイデア|맞아[!.]|좋은 생각"#),
    ]
    private static let request = try! NSRegularExpression(pattern:#"^\s*(please |can you |could you |would you |hey,? )?(write|translate|summari[sz]e|explain|fix|rewrite|draft|list|calculate|generate|create|find|search|make|define|compare|show|tell me)\b|^\s*(請|请)?(幫我|帮我|翻譯|翻译|寫|写|解釋|解释|總結|总结|列出|改寫|改写)|```"#,options:[.caseInsensitive])
    private static let feeling = try! NSRegularExpression(pattern:#"[!！]|\b(i'?m|i feel|we'?re|my (mom|mum|dad|dog|cat|friend|sister|brother|boss|son|daughter|birthday))\b|我(好|很|真|超|終於|终于|的)|\p{Emoji_Presentation}|なんだ|よ[!！]"#,options:[.caseInsensitive])

    /// `turns` ends with the message Dot has just read.
    static func consider(_ turns:[LocalTurn]) -> Verdict {
        guard let last = turns.last, last.role == "user", last.dotReaction == nil,
              last.plugin == nil, last.failed != true else { return .none }
        let text = last.content.trimmingCharacters(in:.whitespacesAndNewlines)
        let range = NSRange(text.startIndex...,in:text)
        // A task wants an answer. A long brief or a quotation is not a feeling.
        guard (2...280).contains(text.count), request.firstMatch(in:text,range:range) == nil else { return .none }
        let mine = turns.filter { $0.role == "user" }.dropLast()
        let gap = mine.reversed().firstIndex { $0.dotReaction != nil }.map { mine.reversed().distance(from:mine.reversed().startIndex,to:$0) } ?? Int.max
        let previous = mine.last { $0.dotReaction != nil }?.dotReaction
        for cue in cues where cue.matches(text) {
            // The same face twice in a short stretch reads as a reflex.
            let needed = cue.emoji == previous ? cue.spacing+2 : cue.spacing
            return gap >= needed ? .react(cue.emoji) : .none
        }
        let question = text.hasSuffix("?") || text.hasSuffix("？")
        guard gap >= 4, !question, text.count >= 12, feeling.firstMatch(in:text,range:range) != nil else { return .none }
        return .ask
    }

    static let instruction = """
    You decide whether a close friend would tap an emoji reaction on the last message. \
    Most messages get none. React only to humor, sad or tender news, real excitement, surprise, or strong agreement. \
    Answer with NONE or with exactly one of: ❤️ 👍 🔥 😂 😮
    """

    /// Anything other than a lone, allowed emoji means no reaction.
    static func parse(_ answer:String) -> String? {
        let text = DotContext.stripControlTokens(answer)
        guard text.range(of:"none",options:.caseInsensitive) == nil else { return nil }
        let found = LocalTurn.reactions.filter { emoji in
            emoji != "👎" && text.unicodeScalars.contains(emoji.unicodeScalars.first!)
        }
        return found.count == 1 && text.count <= 12 ? found[0] : nil
    }
}
