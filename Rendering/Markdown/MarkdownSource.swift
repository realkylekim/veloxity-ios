import Foundation

/// Foundation reads CommonMark with tables and strikethrough. People and models write a good deal more: footnotes,
/// notes, task lists, folded parts, highlights, definitions, HTML and Chinese without spaces around the stars. This
/// rewrites those into something Foundation reads, and leaves everything else as it was.
nonisolated enum MarkdownSource {
    /// Holds a star to the punctuation beside it. Removed again once the text is parsed.
    static let glue = "\u{E000}", term = "\u{E001}", note = "\u{E002}"
    static let fold = "vx-fold"

    static func prepare(_ source:String) -> String {
        guard source.utf8.contains(where:{ "*_~=+^[:<\\{-".utf8.contains($0) }) else { return source }
        var lines = source.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n")
        lines = front(lines)
        lines = blocks(lines)
        var (rows,notes) = footnotes(lines)
        rows = indent(rows)
        var order:[String] = [], fence:Substring?, heads:[String]?
        if rows.contains(where:{ $0.trimmingCharacters(in:.whitespaces).uppercased() == "[TOC]" }) { heads = rows.filter { $0.firstMatch(of:/^#{1,6}\s/) != nil }.map { row in
            let level = row.prefix { $0 == "#" }.count
            return String(repeating:"  ",count:level - 1) + "- " + row.drop { $0 == "#" }.trimmingCharacters(in:.whitespaces)
        } }
        var out:[String] = []
        for (index,row) in rows.enumerated() {
            let bare = row.drop { $0 == " " || $0 == "\t" || $0 == ">" }
            if let open = fence { out.append(row); if bare.hasPrefix(open), bare.allSatisfy({ $0 == open.first || $0.isWhitespace }) { fence = nil }; continue }
            if bare.hasPrefix("```") || bare.hasPrefix("~~~") { let mark = bare.prefix { $0 == bare.first }; if !bare.dropFirst(mark.count).contains("`") { fence = mark; out.append(row); continue } }
            // A picture or map that is still being looked for. The app puts it in when the answer is written.
            if row.firstMatch(of:/^\s*(?:[-*]\s+)?\[\[(?:$|p$|pi|m$|ma)/) != nil, row.firstMatch(of:/^\s*(?:[-*]\s+)?\[\[\s*(?:$|p[ictures]*\s*(?:$|[:：])|m[ap]*\s*(?:$|[:：]))/) != nil { continue }
            if row.hasPrefix("    "), index == 0 || rows[index - 1].isEmpty, !(rows[..<index].last { !$0.isEmpty }?.firstMatch(of:/^\s*([-+*]|\d+[.)])\s/) != nil) { out.append(row); continue }
            if let heads, row.trimmingCharacters(in:.whitespaces).uppercased() == "[TOC]" { out += heads; continue }
            // An abbreviation explains itself in the text, so only its line goes.
            if row.firstMatch(of:/^\*\[[^\]]+\]:\s/) != nil { continue }
            var row = row
            if let id = row.firstMatch(of:/^(#{1,6}\s.*?)\s*\{#[\w-]+\}\s*$/) { row = String(id.1) }
            if let head = row.firstMatch(of:/^(\s*(?:>\s*)+)\[!(\w+)\][+-]?\s*(.*)$/) {
                out.append(String(head.1) + "**" + note + head.2.uppercased() + note + (head.3.isEmpty ? "" : head.3) + "**")
                out.append(String(head.1))
                continue
            }
            if let about = row.firstMatch(of:/^:\s+(\S.*)$/), let last = out.lastIndex(where:{ !$0.isEmpty }), !out[last].hasPrefix("|") {
                if !out[last].hasPrefix("- " + term) { out[last] = "**" + out[last].trimmingCharacters(in:.whitespaces) + "**"; out.append("") }
                out.append("- " + term + inline(String(about.1),notes,&order))
                continue
            }
            out.append(inline(row,notes,&order))
        }
        // Half a drawing is only its code. It waits for the rest.
        if fence != nil, let start = out.lastIndex(where:{ $0.firstMatch(of:/^\s*(?:```+|~~~+)\s*(?:chart|mermaid)\b/) != nil }) { out.removeSubrange(start...); out.append("…") }
        let used = order.compactMap { id in notes[id].map { (id,$0) } }
        if !used.isEmpty {
            out += ["","---",""]
            var none:[String] = []
            for (index,(_,text)) in used.enumerated() { out.append("\(index + 1). " + inline(text,[:],&none)) }
        }
        return out.joined(separator:"\n")
    }

    // MARK: Blocks

    /// Details at the top of a file, between two lines of dashes.
    private static func front(_ lines:[String]) -> [String] {
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(where:{ $0 == "---" || $0 == "..." }), end > 1, end < 60,
              lines[1..<end].allSatisfy({ $0.isEmpty || $0.hasPrefix(" ") || $0.hasPrefix("-") || $0.contains(":") }) else { return lines }
        return ["```yaml"] + lines[1..<end] + ["```"] + lines[(end + 1)...]
    }

    /// Formulas on their own, folded parts and HTML.
    private static func blocks(_ lines:[String]) -> [String] {
        var out:[String] = [], at = 0, fence:Substring?
        while at < lines.count {
            let line = lines[at], bare = line.drop { $0 == " " }
            if let open = fence { out.append(line); if bare.hasPrefix(open) { fence = nil }; at += 1; continue }
            if bare.hasPrefix("```math") || bare.hasPrefix("```latex") || bare.hasPrefix("```tex"), let end = lines[(at + 1)...].firstIndex(where:{ $0.drop { $0 == " " }.hasPrefix("```") }) {
                out += ["","$$" + lines[(at + 1)..<end].joined(separator:" ") + "$$",""]
                at = end + 1
                continue
            }
            if bare.hasPrefix("```") || bare.hasPrefix("~~~") { fence = bare.prefix { $0 == bare.first }; out.append(line); at += 1; continue }
            if let name = bare.firstMatch(of:/^\\begin\{(equation|align|aligned|gather|cases|matrix|pmatrix|bmatrix|vmatrix|split|eqnarray)(\*?)\}/),
               let end = lines[at...].firstIndex(where:{ $0.contains("\\end{\(name.1)\(name.2)}") }) {
                var tex = lines[at...end].joined(separator:" ")
                // These only number a line, which a reply never needs.
                for outer in ["equation","equation*"] { tex = tex.replacingOccurrences(of:"\\begin{\(outer)}",with:"").replacingOccurrences(of:"\\end{\(outer)}",with:"") }
                tex = tex.replacingOccurrences(of:"{align*}",with:"{aligned}").replacingOccurrences(of:"{align}",with:"{aligned}")
                out += ["","$$" + tex + "$$",""]
                at = end + 1
                continue
            }
            if let tag = bare.firstMatch(of:/^<(details|table|ul|ol|dl|p|div|center|section|article|figure|picture|blockquote|pre|h[1-6]|hr)\b/.ignoresCase()) {
                let name = tag.1.lowercased(), end = close(name,lines,at)
                let html = lines[at...end].joined(separator:"\n")
                if name == "details" {
                    let title = html.firstMatch(of:/(?is)<summary[^>]*>(.*?)<\/summary>/).map { HTMLMarkdown.convert(String($0.1)).trimmingCharacters(in:.whitespacesAndNewlines) } ?? ""
                    var body = html.replacing(/(?is)<summary[^>]*>.*?<\/summary>/,with:"").replacing(/(?i)^\s*<details[^>]*>/,with:"")
                    if let last = body.range(of:"</details>",options:[.caseInsensitive,.backwards]) { body.removeSubrange(last) }
                    out += ["",String(repeating:"~",count:9) + fold,title.isEmpty ? "…" : title.replacingOccurrences(of:"\n",with:" "),body.trimmingCharacters(in:.whitespacesAndNewlines),String(repeating:"~",count:9),""]
                } else { out += [""] + HTMLMarkdown.convert(html).components(separatedBy:"\n") + [""] }
                at = end + 1
                continue
            }
            out.append(line)
            at += 1
        }
        return out
    }
    private static func close(_ name:String,_ lines:[String],_ start:Int) -> Int {
        guard name != "hr" else { return start }
        var open = 0
        for at in start..<lines.count {
            let low = lines[at].lowercased()
            open += low.ranges(of:"<" + name).filter { r in r.upperBound == low.endIndex || !(low[r.upperBound].isLetter || low[r.upperBound].isNumber) }.count - low.ranges(of:"</" + name).count
            if open <= 0 { return at }
        }
        // Still being written.
        return lines.count - 1
    }

    private static func footnotes(_ lines:[String]) -> ([String],[String:String]) {
        guard lines.contains(where:{ $0.contains("[^") }) else { return (lines,[:]) }
        var rest:[String] = [], notes:[String:String] = [:], open:String?
        for line in lines {
            if let note = line.firstMatch(of:/^ {0,3}\[\^([^\]\s]+)\]:\s*(.*)$/) { open = String(note.1); notes[open!] = String(note.2); continue }
            if let id = open {
                if line.hasPrefix("    ") || line.hasPrefix("\t") { notes[id]! += " " + line.trimmingCharacters(in:.whitespaces); continue }
                if line.trimmingCharacters(in:.whitespaces).isEmpty { rest.append(line); continue }
                open = nil
            }
            rest.append(line)
        }
        return (rest,notes)
    }

    /// Lists inside a numbered list are often indented by two, and Markdown wants three.
    private static func indent(_ lines:[String]) -> [String] {
        guard lines.contains(where:{ $0.hasPrefix("  ") || $0.hasPrefix("\t") }) else { return lines }
        var levels:[(raw:Int,out:Int,content:Int)] = [], out:[String] = [], blank = false
        for line in lines {
            let raw = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }, body = line.drop { $0 == " " || $0 == "\t" }
            guard !body.isEmpty else { out.append(""); blank = true; continue }
            if let item = body.firstMatch(of:/^([-+*]|\d{1,9}[.)])( +)\S/), raw <= 3 || !levels.isEmpty {
                while let last = levels.last, last.raw >= raw || raw - last.raw < 2 { levels.removeLast() }
                let shift = levels.last.map { $0.out + $0.content } ?? min(raw,3)
                levels.append((raw,shift,item.1.count + min(4,item.2.count)))
                out.append(String(repeating:" ",count:shift) + body)
            } else if let last = levels.last, raw > last.raw, raw >= 2 {
                out.append(String(repeating:" ",count:last.out + last.content + max(0,raw - last.raw - last.content)) + body)
            } else {
                if blank || body.first == "#" || body.first == "`" || body.first == "|" { levels = [] }
                out.append(line)
            }
            blank = false
        }
        return out
    }

    // MARK: Words

    /// Code, formulas and addresses are not words.
    private static let kept = try! NSRegularExpression(pattern:#"`+[^`\n]*`+|\$\$.+?\$\$|(?<![\\$])\$(?![\s$])[^$\n]+?(?<!\s)\$(?!\d)|\\\(.+?\\\)|\\\[.+?\\\]|\]\([^)\s]*(?:\s+"[^"]*")?\)|https?://[^\s<>)\]]+|<https?://[^>]+>|VXMath\w+"#)

    private static func inline(_ line:String,_ notes:[String:String],_ order:inout [String]) -> String {
        guard line.contains(where:{ "*_~=+^[:{".contains($0) }) else { return line }
        let whole = line as NSString
        var out = "", at = 0
        func words(_ range:NSRange) -> String { rewrite(whole.substring(with:range),notes,&order) }
        for match in kept.matches(in:line,range:NSRange(location:0,length:whole.length)) {
            out += words(NSRange(location:at,length:match.range.location - at)) + whole.substring(with:match.range)
            at = NSMaxRange(match.range)
        }
        out += words(NSRange(location:at,length:whole.length - at))
        return stars(out)
    }
    private static func rewrite(_ text:String,_ notes:[String:String],_ order:inout [String]) -> String {
        var text = text
        if text.contains("{") { text = text.replacing(/\{\+\+(.+?)\+\+\}/) { "<ins>\($0.1)</ins>" }.replacing(/\{--(.+?)--\}/) { "<del>\($0.1)</del>" }.replacing(/\{==(.+?)==\}/) { "<mark>\($0.1)</mark>" }.replacing(/\{>>.*?<<\}/,with:"") }
        if text.contains("==") { text = text.replacing(/==([^\s=](?:[^=\n]*[^\s=])?)==/) { "<mark>\($0.1)</mark>" } }
        if text.contains("++") { text = text.replacing(/(^|[^\w+])\+\+([^\s+](?:[^+\n]*[^\s+])?)\+\+/) { "\($0.1)<ins>\($0.2)</ins>" } }
        if text.contains("[^") {
            text = text.replacing(/\[\^([^\]\s]+)\]/) { match in
                let id = String(match.1)
                guard notes[id] != nil else { return String(match.0) }
                if !order.contains(id) { order.append(id) }
                return "<sup>\(order.firstIndex(of:id)! + 1)</sup>"
            }
        }
        if text.contains("^") { text = text.replacing(/\^([^\s^\[\]]{1,24})\^/) { "<sup>\($0.1)</sup>" } }
        if text.contains("~") { text = text.replacing(/([\p{L}\p{N}\)])~([^\s~]{1,12})~(?!~)/) { "\($0.1)<sub>\($0.2)</sub>" } }
        if text.contains("[[") { text = text.replacing(/\[\[([^\]|\n]*[^\]|\d\s][^\]|\n]*)(?:\|([^\]\n]+))?\]\]/) { String($0.2 ?? $0.1) } }
        if text.contains(":") { text = text.replacing(/:([a-z0-9_+\-]{2,30}):/) { MarkdownEmoji.names[String($0.1)] ?? String($0.0) } }
        return text
    }

    private static func isAsian(_ mark:Character) -> Bool { mark.unicodeScalars.first.map { (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7A3).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) || (0x2018...0x201D).contains($0.value) } ?? false }
    private static func isMark(_ mark:Character) -> Bool { mark.isPunctuation || mark.isSymbol }
    /// Stars beside Chinese punctuation do not count as bold in Markdown, because it looks for spaces that Chinese does
    /// not have. `**山莊（Hills）**是` is meant to be bold.
    private static func stars(_ line:String) -> String {
        guard line.contains(where:{ $0 == "*" || $0 == "_" || $0 == "~" }), line.contains(where:isAsian) else { return line }
        let marks = Array(line)
        var out = "", at = 0, open:[String] = [], code = false
        while at < marks.count {
            let mark = marks[at]
            if mark == "`" { code.toggle() }
            guard !code, mark == "*" || mark == "_" || mark == "~", at == 0 || marks[at - 1] != "\\" else { out.append(mark); at += 1; continue }
            var end = at
            while end < marks.count, marks[end] == mark { end += 1 }
            var run = String(marks[at..<end])
            let before = at > 0 ? marks[at - 1] : nil, after = end < marks.count ? marks[end] : nil
            let near = [before,after].compactMap { $0 }.contains(where:isAsian)
            // An underscore never works inside a word, and Chinese has no word breaks.
            if mark == "_", near, run.count <= 3 { run = String(repeating:"*",count:run.count) }
            if run.count <= 3, near {
                if let last = open.lastIndex(of:run), let before, !before.isWhitespace {
                    open.removeSubrange(last...)
                    if isMark(before), let after, !after.isWhitespace, !isMark(after) { out += glue }
                    out += run
                } else {
                    if let after, !after.isWhitespace { open.append(run) }
                    out += run
                    if let after, isMark(after), let before, !before.isWhitespace, !isMark(before) { out += glue }
                }
            } else {
                if let last = open.lastIndex(of:run) { open.removeSubrange(last...) } else if let after, !after.isWhitespace { open.append(run) }
                out += run
            }
            at = end
        }
        return out
    }
}

/// The HTML that turns up inside Markdown, as Markdown.
nonisolated enum HTMLMarkdown {
    static func value(_ name:String,_ tag:some StringProtocol) -> String? {
        guard let find = try? NSRegularExpression(pattern:"(?i)\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))") else { return nil }
        let text = String(tag)
        guard let match = find.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
        return (1...3).lazy.compactMap { Range(match.range(at:$0),in:text) }.first.map { String(text[$0]) }
    }
    static func convert(_ html:String) -> String {
        var out = "", lists:[(ordered:Bool,count:Int)] = [], quote = 0, pre = false, rows:[[String]] = [], cell:String?, inTable = false, links:[String] = []
        func write(_ text:String) { if cell != nil { cell! += text } else { out += text } }
        func block() { guard cell == nil else { return }; while out.hasSuffix(" ") { out.removeLast() }; if !out.isEmpty, !out.hasSuffix("\n\n") { out += out.hasSuffix("\n") ? "\n" : "\n\n" }; if quote > 0 { out += String(repeating:"> ",count:quote) } }
        for token in html.matches(of:/(?s)<!--.*?-->|<(\/?)([a-zA-Z][a-zA-Z0-9]*)((?:"[^"]*"|'[^']*'|[^>"'])*)>|[^<]+|</) {
            guard let raw = token.2 else {
                var text = String(token.0)
                if text.hasPrefix("<!--") { continue }
                if pre { text = text.replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">").replacingOccurrences(of:"&quot;",with:"\"").replacingOccurrences(of:"&#39;",with:"'").replacingOccurrences(of:"&amp;",with:"&") }
                else {
                    text = text.replacing(/\s+/,with:" ")
                    if out.isEmpty || out.hasSuffix("\n") || out.hasSuffix("> "), cell == nil { text = String(text.drop { $0 == " " }) }
                    if inTable, cell == nil { continue }
                }
                write(text)
                continue
            }
            let ends = token.1 == "/", name = raw.lowercased(), rest = token.3 ?? ""
            switch name {
            case "h1","h2","h3","h4","h5","h6": block(); if !ends { out += String(repeating:"#",count:Int(name.suffix(1)) ?? 1) + " " }
            case "p","div","center","section","article","figure","figcaption","dl","header","footer","main": block()
            case "dt": if ends { write("\n") } else { block() }
            case "dd": if ends { write("\n") } else { write(": ") }
            case "br": write(cell != nil ? "<br>" : "  \n")
            case "hr": block(); out += "---"; block()
            case "blockquote": quote = max(0,quote + (ends ? -1 : 1)); block()
            case "ul","ol": if ends { _ = lists.popLast(); if lists.isEmpty { block() } } else { if lists.isEmpty { block() }; lists.append((name == "ol",0)) }
            case "li":
                guard !ends else { continue }
                if !out.hasSuffix("\n"), !out.isEmpty { out += "\n" }
                if lists.isEmpty { lists.append((false,0)) }
                lists[lists.count - 1].count += 1
                let last = lists[lists.count - 1]
                out += String(repeating:"   ",count:lists.count - 1) + (last.ordered ? "\(last.count). " : "- ")
            case "pre": pre = !ends; if ends { if !out.hasSuffix("\n") { out += "\n" }; out += "```\n" } else { block(); out += "```" }
            case "code":
                if pre { if !ends { out += (value("class",rest)?.firstMatch(of:/(?:language|lang)-([\w+#-]+)/).map { String($0.1) } ?? "") + "\n" } } else { write("`") }
            case "table": if ends { inTable = false; out += table(rows); rows = [] } else { block(); inTable = true }
            case "tr": if !ends { rows.append([]) }
            case "td","th": if ends { if rows.isEmpty { rows.append([]) }; rows[rows.count - 1].append((cell ?? "").trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"|",with:"\\|").replacingOccurrences(of:"\n",with:" ")); cell = nil } else { cell = "" }
            case "a": if ends { write("](" + (links.popLast() ?? "") + ")") } else { links.append(value("href",rest) ?? ""); write("[") }
            case "img": if let source = value("src",rest) { write("![\(value("alt",rest) ?? "")](\(source))") }
            case "source","tbody","thead","tfoot","colgroup","col","caption","picture","span","font": break
            default: write(String(token.0))
            }
        }
        return out
    }
    private static func table(_ rows:[[String]]) -> String {
        let rows = rows.filter { !$0.isEmpty }
        guard let most = rows.map(\.count).max() else { return "" }
        let lines = rows.map { "| " + ($0 + Array(repeating:"",count:most - $0.count)).joined(separator:" | ") + " |" }
        return ([lines[0],"|" + String(repeating:" --- |",count:most)] + lines.dropFirst()).joined(separator:"\n") + "\n\n"
    }
}

/// Names for emoji, as GitHub and Slack write them.
nonisolated enum MarkdownEmoji {
    static let names:[String:String] = {
        let list = """
        smile 😄 smiley 😃 grinning 😀 grin 😁 laughing 😆 joy 😂 rofl 🤣 wink 😉 blush 😊 innocent 😇 heart_eyes 😍 star_struck 🤩 kissing_heart 😘 yum 😋 stuck_out_tongue 😛 thinking 🤔 neutral_face 😐 expressionless 😑 smirk 😏 unamused 😒 roll_eyes 🙄 relieved 😌 pensive 😔 sleepy 😪 sleeping 😴 mask 😷 dizzy_face 😵 exploding_head 🤯 cowboy_hat_face 🤠 partying_face 🥳 sunglasses 😎 nerd_face 🤓 confused 😕 worried 😟 open_mouth 😮 astonished 😲 flushed 😳 pleading_face 🥺 fearful 😨 cry 😢 sob 😭 scream 😱 weary 😩 tired_face 😫 triumph 😤 rage 😡 angry 😠 skull 💀 ghost 👻 alien 👽 robot 🤖 poop 💩 hankey 💩 heart ❤️ orange_heart 🧡 yellow_heart 💛 green_heart 💚 blue_heart 💙 purple_heart 💜 black_heart 🖤 white_heart 🤍 broken_heart 💔 sparkling_heart 💖 two_hearts 💕 100 💯 boom 💥 collision 💥 dizzy 💫 sweat_drops 💦 dash 💨 speech_balloon 💬 thought_balloon 💭 zzz 💤 wave 👋 raised_hand ✋ ok_hand 👌 pinching_hand 🤏 v ✌️ crossed_fingers 🤞 metal 🤘 call_me_hand 🤙 point_left 👈 point_right 👉 point_up_2 👆 point_down 👇 point_up ☝️ +1 👍 thumbsup 👍 -1 👎 thumbsdown 👎 fist ✊ facepunch 👊 punch 👊 clap 👏 raised_hands 🙌 open_hands 👐 handshake 🤝 pray 🙏 writing_hand ✍️ muscle 💪 brain 🧠 eyes 👀 eye 👁️ baby 👶 boy 👦 girl 👧 man 👨 woman 👩 shrug 🤷 facepalm 🤦 running 🏃 dancer 💃 family 👪 dog 🐶 cat 🐱 mouse 🐭 rabbit 🐰 fox_face 🦊 bear 🐻 panda_face 🐼 koala 🐨 tiger 🐯 lion 🦁 cow 🐮 pig 🐷 frog 🐸 monkey_face 🐵 chicken 🐔 penguin 🐧 bird 🐦 owl 🦉 unicorn 🦄 bee 🐝 bug 🐛 butterfly 🦋 snail 🐌 turtle 🐢 snake 🐍 octopus 🐙 fish 🐟 dolphin 🐬 whale 🐳 elephant 🐘 cactus 🌵 christmas_tree 🎄 evergreen_tree 🌲 palm_tree 🌴 seedling 🌱 herb 🌿 four_leaf_clover 🍀 maple_leaf 🍁 leaves 🍃 cherry_blossom 🌸 rose 🌹 sunflower 🌻 tulip 🌷 earth_americas 🌎 earth_africa 🌍 earth_asia 🌏 globe_with_meridians 🌐 full_moon 🌕 crescent_moon 🌙 sunny ☀️ sun_with_face 🌞 star ⭐ star2 🌟 sparkles ✨ zap ⚡ fire 🔥 rainbow 🌈 cloud ☁️ partly_sunny ⛅ umbrella ☔ snowflake ❄️ snowman ⛄ ocean 🌊 droplet 💧 apple 🍎 green_apple 🍏 lemon 🍋 banana 🍌 watermelon 🍉 grapes 🍇 strawberry 🍓 cherries 🍒 peach 🍑 mango 🥭 pineapple 🍍 coconut 🥥 kiwi_fruit 🥝 tomato 🍅 eggplant 🍆 avocado 🥑 broccoli 🥦 carrot 🥕 corn 🌽 bread 🍞 croissant 🥐 cheese 🧀 egg 🥚 fried_egg 🍳 bacon 🥓 hamburger 🍔 fries 🍟 pizza 🍕 hotdog 🌭 sandwich 🥪 taco 🌮 burrito 🌯 ramen 🍜 spaghetti 🍝 sushi 🍣 rice 🍚 curry 🍛 icecream 🍦 doughnut 🍩 cookie 🍪 birthday 🎂 cake 🍰 chocolate_bar 🍫 candy 🍬 honey_pot 🍯 coffee ☕ tea 🍵 beer 🍺 beers 🍻 wine_glass 🍷 cocktail 🍸 champagne 🍾 soccer ⚽ basketball 🏀 football 🏈 baseball ⚾ tennis 🎾 trophy 🏆 medal_sports 🏅 1st_place_medal 🥇 2nd_place_medal 🥈 3rd_place_medal 🥉 dart 🎯 video_game 🎮 game_die 🎲 art 🎨 musical_note 🎵 notes 🎶 microphone 🎤 headphones 🎧 guitar 🎸 clapper 🎬 car 🚗 taxi 🚕 bus 🚌 bike 🚲 train 🚆 airplane ✈️ rocket 🚀 ship 🚢 anchor ⚓ house 🏠 office 🏢 hospital 🏥 school 🏫 hotel 🏨 beach_umbrella 🏖️ mountain ⛰️ world_map 🗺️ watch ⌚ iphone 📱 computer 💻 keyboard ⌨️ desktop_computer 🖥️ camera 📷 tv 📺 battery 🔋 electric_plug 🔌 bulb 💡 flashlight 🔦 moneybag 💰 dollar 💵 credit_card 💳 gem 💎 wrench 🔧 hammer 🔨 hammer_and_wrench 🛠️ nut_and_bolt 🔩 gear ⚙️ link 🔗 magnet 🧲 microscope 🔬 telescope 🔭 syringe 💉 pill 💊 dna 🧬 test_tube 🧪 key 🔑 lock 🔒 unlock 🔓 closed_lock_with_key 🔐 shield 🛡️ gift 🎁 tada 🎉 confetti_ball 🎊 balloon 🎈 envelope ✉️ email 📧 inbox_tray 📥 outbox_tray 📤 package 📦 mailbox 📫 pencil 📝 memo 📝 pencil2 ✏️ page_facing_up 📄 file_folder 📁 open_file_folder 📂 calendar 📆 date 📅 chart_with_upwards_trend 📈 chart_with_downwards_trend 📉 bar_chart 📊 clipboard 📋 pushpin 📌 round_pushpin 📍 paperclip 📎 straight_ruler 📏 scissors ✂️ wastebasket 🗑️ book 📖 books 📚 notebook 📓 bookmark 🔖 label 🏷️ newspaper 📰 mag 🔍 mag_right 🔎 bell 🔔 no_bell 🔕 loudspeaker 📢 mega 📣 hourglass ⌛ hourglass_flowing_sand ⏳ alarm_clock ⏰ stopwatch ⏱️ warning ⚠️ no_entry ⛔ no_entry_sign 🚫 construction 🚧 rotating_light 🚨 stop_sign 🛑 recycle ♻️ white_check_mark ✅ heavy_check_mark ✔️ ballot_box_with_check ☑️ x ❌ heavy_multiplication_x ✖️ negative_squared_cross_mark ❎ question ❓ grey_question ❔ exclamation ❗ heavy_exclamation_mark ❗ bangbang ‼️ interrobang ⁉️ heavy_plus_sign ➕ heavy_minus_sign ➖ infinity ♾️ red_circle 🔴 orange_circle 🟠 yellow_circle 🟡 green_circle 🟢 large_blue_circle 🔵 purple_circle 🟣 black_circle ⚫ white_circle ⚪ red_square 🟥 green_square 🟩 blue_square 🟦 arrow_up ⬆️ arrow_down ⬇️ arrow_left ⬅️ arrow_right ➡️ arrow_upper_right ↗️ arrows_counterclockwise 🔄 back 🔙 soon 🔜 top 🔝 new 🆕 free 🆓 ok 🆗 sos 🆘 information_source ℹ️ copyright ©️ registered ®️ tm ™️ one 1️⃣ two 2️⃣ three 3️⃣ four 4️⃣ five 5️⃣ six 6️⃣ seven 7️⃣ eight 8️⃣ nine 9️⃣ keycap_ten 🔟 zero 0️⃣ checkered_flag 🏁 triangular_flag_on_post 🚩 white_flag 🏳️ rainbow_flag 🏳️‍🌈 jp 🇯🇵 us 🇺🇸 uk 🇬🇧 gb 🇬🇧 fr 🇫🇷 de 🇩🇪 es 🇪🇸 it 🇮🇹 kr 🇰🇷 cn 🇨🇳 tw 🇹🇼
        """.split(whereSeparator:\.isWhitespace)
        var names:[String:String] = [:]
        for at in stride(from:0,to:list.count - 1,by:2) { names[String(list[at])] = String(list[at + 1]) }
        return names
    }()
}
