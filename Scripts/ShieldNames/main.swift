// From the package root:
// swiftc -O -swift-version 5 Sources/AI/Shield/Shield{Tokens,Lexicon}.swift Training/*.swift -o .build/train && .build/train
import Foundation
import CreateML
import CoreML
import NaturalLanguage

struct Generator:Sendable {
    var state:UInt64 = 7182899
    mutating func next(_ n:Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 32) % n
    }
    mutating func choose(_ list:String,_ separator:Character = " ") -> String {
        let choices = list.split(separator:separator)
        return String(choices[next(choices.count)])
    }

    mutating func generate(_ language:Int,_ i:Int) -> (tokens:[String],labels:[String]) {
        let c = Corpus.languages[language], chat = Conversation.languages[language]
        let everyday = next(5) < 3
        let stem = choose(c.stems), street = choose(c.stems)
        var name = choose(everyday ? chat.first : c.first) + (language < 4 ? "" : " ") + choose(everyday ? chat.last : c.last)
        if language == 10 && i % 4 == 0 { name = name.replacingOccurrences(of:" ",with:" van ") }
        let org = choose(next(3) == 0 ? chat.firms : c.firms,"/").replacingOccurrences(of:"*",with:stem)
        let number = String(1+next(360))
        let address = choose(next(3) == 0 ? chat.roads : c.streets,"/").replacingOccurrences(of:"*",with:street).replacingOccurrences(of:"#",with:number)
        let extra = ["P","O","A","P | O | A","O — P","✉️ P (O)","// P: update later","// reviewed by P",
                     "cc: P","TODO: P → O","P <dev@example.invalid>","From: P","Attn: P","contact = 'P'",
                     "recipient: P, address: A","Hi P, 謝謝","O // billing","会社: O","shipping_address = \"A\"",
                     "Hey P 👋","📌 A","re: O","P / A","P, please check O","@team: P & P"]
        let surroundings = [
            ("訊息已傳給/另外請/今天先找/聽說/請通知/交由/我想/旁邊的/關於/麻煩/我們和/已經/你認識/昨天", "也要參加/那裡見/已經到家/會寄信/的檔案/可以嗎/嗎？/會處理/，好嗎/要回來/很方便/這邊"),
            ("等/关于/已经告诉/转给/约好/请/明早/再去/印象中/客户/这个/登记/能联系/我看", "还有空/要过来/需要签名/也同意了/的朋友/有消息/还在吗/说明天再打/发的/，收到/吧/几点到"),
            ("今日/次に/今から/やっと/まずは/あの/今朝/これは/それで/昨日/こちらの", "ですか/と話した/から聞いた/のこと/さんへ/ちゃんの/しかいない/を見た/なら安心/まで行こう/にあります"),
            ("여기/오늘은/지난번에/내일/갑자기/다시/혹시/아까", "씨를 봤어요/뒤쪽이에요/정보 확인/맞아요/도착/분실물/건너편/이쪽입니다"),
            ("she said/i spoke with/yesterday/but/also/would you tell/we spoke to/for/by/refer to/could/ask about", "by then/was early/over there/currently closed/for details/sent us a note/will join us/already knows/is coming soon"),
            ("merci pour/on demande/demain chez/elle cherche/ici/avec/pour le compte de", "sur place/au bureau/nous répond/sera là/a oublié/le matin"),
            ("für/dort bei/gestern war/sag bitte/gleich/wohl/bitte an", "ist krank/morgen früh/hat frei/braucht Hilfe/im Büro/ist im Urlaub"),
            ("ayer/una carta de/para/es para/con/por aquí/esperando a", "para mañana/está listo/dijo que sí/otra vez/no pudo/hoy"),
            ("con/per/da/domani/il turno di/questo è/avete visto", "sul posto/adesso/ha risposto/in arrivo/era qui/va bene"),
            ("ontem/para/com/mandou para/o pedido de/aguardando", "também/hoje cedo/mais tarde/de novo/por aqui"),
            ("voor/van/met/over/bij/vraag aan/graag naar", "heeft haast/komt ook/gaat weg/is van ons/is hier"),
            ("من فضلك/سجل عند/خبر من/لدى/تذكير إلى/أرسل مع/كان/باسم", "في الطريق/اليوم فقط/أمس/هنا/الآن/قبل قليل/على الفور"),
            ("של/הודעה אל/פרטים של/עם/היה אצל/מאת/עבור", "עכשיו/לפני שעה/היום/כאן/כבר הגיע/מחר בבוקר")
        ][language]
        let gap = language < 3 ? "" : " "
        let context = choose(surroundings.0,"/")+gap+choose("P P P O O A")+gap+choose(surroundings.1,"/")
        let phrase = next(3) == 0 ? choose(chat.phrases,"/") : i % 5 == 0 ? extra[next(extra.count)] : i % 3 == 0 ? context : choose(c.phrases,"/")
        let lower = next(8) == 0
        var text = "", spans = [(Range<Int>,String)]()
        if i % 4 == 0 { text = choose("✍️ /- /• /🔥 /→ /# /... ","/") }
        if i % 4 == 1 {
            let phrase = choose(next(3) == 0 ? c.negatives : chat.ordinary,"/")
            if (4...10).contains(language), next(4) == 0 {
                let product = choose("Pixel Galaxy Pad Console Cloud Phone Book Camera Tablet Watch Buds Studio")
                text += stem + product + " " + choose("Pro Max Mini Plus Ultra Air Lite HD") + " " + number
            } else {
                text += phrase + choose("!/?/…/ 👍/ /./ 😎","/")
            }
        } else {
            for (index,ch) in phrase.enumerated() {
                let adjacent = [index-1,index+1].contains { n in
                    guard n >= 0, n < phrase.count else { return false }
                    let c = phrase[phrase.index(phrase.startIndex,offsetBy:n)]
                    return c.isASCII && c.isLetter
                }
                if adjacent { text.append(ch); continue }
                guard let entity = ["P":name,"O":org,"A":address][String(ch)] else { text.append(ch); continue }
                let start = text.utf16.count
                text += lower ? entity.lowercased() : entity
                spans.append((start..<text.utf16.count,String(ch)))
            }
        }
        let tokens = ShieldTokens.read(text)
        var labels = Array(repeating:"O",count:tokens.count)
        for (range,kind) in spans {
            guard let start = tokens.firstIndex(where:{ $0.range.lowerBound == range.lowerBound }),
                  let end = tokens.lastIndex(where:{ $0.range.upperBound == range.upperBound }) else {
                fatalError("Token crosses annotation: \(text) \(range) \(tokens.map(\.value))")
            }
            for j in start...end { labels[j] = (j == start ? "B-" : "I-") + kind }
        }
        // Keep some positives and negatives independent of dictionary coverage.
        let features = tokens.map { token -> String in
            if token.feature == "given", next(3) == 0 {
                if language == 11 { return "arabic" }
                if language == 12 { return "hebrew" }
                return token.value.first?.isUppercase == true ? "capital" : "lower"
            }
            return token.feature
        }
        return (features,labels)
    }
}

var generator = Generator()
let data = (0..<4800).flatMap { i in Corpus.languages.indices.map { generator.generate($0,i) } }
print("training",data.count,data.reduce(0) { $0+$1.tokens.count })
let tagger = try MLWordTagger(trainingData:data,parameters:.init(validation:.none,algorithm:.crf(revision:1)))
let folder = URL(fileURLWithPath:"Model",isDirectory:true)
let file = folder.appendingPathComponent("ShieldNames.mlmodel")
try tagger.write(to:file)
let bytes = try Data(contentsOf:file).count
guard bytes < 6_000_000 else { fatalError("Model too large: \(bytes)") }
let compiled = try MLModel.compileModel(at:file)
let model = try NLModel(contentsOf:compiled)
let destination = folder.appendingPathComponent("ShieldNames.mlmodelc")
let fm = FileManager.default
if fm.fileExists(atPath:destination.path) { try fm.removeItem(at:destination) }
try fm.copyItem(at:compiled,to:destination)
print(bytes,"bytes",model.configuration.type.rawValue)
let probe = ShieldTokens.read("From: Olia Mirrow").map(\.feature)
print(probe,model.predictedLabels(forTokens:probe),model.predictedLabelHypotheses(forTokens:probe,maximumCount:7))
