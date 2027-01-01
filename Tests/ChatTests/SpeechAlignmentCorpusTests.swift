import XCTest
@testable import Veloxity

/// Writes the training and validation audio used by
/// Scripts/Companion/train_alignment.py. Kokoro reports the exact duration of
/// every phone it renders, so its audio carries ground truth. Runs only when
/// TEST_RUNNER_ALIGNMENT_CORPUS names an engine: kokoro0, kokoro1 or zonos.
@MainActor final class SpeechAlignmentCorpusTests: XCTestCase {
    static let lines: [(language: String, text: String)] = [
        ("en", "I kept the window open all afternoon and let the cold air in."),
        ("en", "She sells fresh fish by the harbor every Thursday morning."),
        ("en", "What time did you finally go to sleep last night?"),
        ("en", "That movie was much better than I thought it would be."),
        ("en", "Please bring both of the blue boxes up from the basement."),
        ("en", "My father used to whistle while he fixed the old radio."),
        ("en", "Nobody knew why the garden gate was open again."),
        ("en", "You should take a break before you push yourself too far."),
        ("en", "Honestly, the soup needs more pepper and maybe some lemon."),
        ("en", "We walked through the empty market and bought three peaches."),
        ("en", "The judge chose a large orange jug for the kitchen shelf."),
        ("en", "Vivian never gave the visitors her full phone number."),
        ("en", "If the weather holds, we could drive out to the lake."),
        ("en", "Put the cup down, close your eyes, and breathe for a moment."),
        ("en", "His voice broke a little when he thanked the whole team."),
        ("en", "Few people believe how far the small boat has traveled."),
        ("en", "Those three brothers both think the path goes north."),
        ("en", "I would rather watch the rain than answer another email."),
        ("en", "The measure of a good day is usually a quiet evening."),
        ("en", "Mom baked apple pie, pumpkin bread, and a pan of brownies."),
        ("en", "Could you show me the way you shuffle those cards?"),
        ("en", "It's your turn. Go on, pick one and don't overthink it."),
        ("en", "A young painter moved to the top floor of our building."),
        ("en", "The puppy jumped over the puddle and rolled in the mud."),
        ("en", "We were laughing so hard that nobody heard the doorbell."),
        ("en", "Every word you wrote there sounded exactly like you."),
        ("en", "Oh no, the bus just left. Well, let's walk then."),
        ("en", "He poured warm milk over the cereal and forgot the spoon."),
        ("en", "Maybe tomorrow we will find a better place to park."),
        ("en", "Thank you for being here. I really mean that."),
        ("zh", "等等，你真的做到了？我太高興了！"),
        ("zh", "你昨晚又沒有睡好，這一點我有點擔心。"),
        ("zh", "外面下雨了，記得帶一把傘再出門。"),
        ("zh", "我剛才把廚房整理了一遍，現在乾淨多了。"),
        ("zh", "這部電影比我想像中好看很多。"),
        ("zh", "媽媽買了一袋蘋果和兩瓶牛奶回家。"),
        ("zh", "別跑太快，路上很滑，小心摔倒。"),
        ("zh", "他不喜歡吃魚，可是很愛喝豆腐湯。"),
        ("zh", "明天早上八點半，我們在車站門口見面。"),
        ("zh", "這個問題其實沒有你說的那麼複雜。"),
        ("zh", "春天來了，公園裡的花全部都開了。"),
        ("zh", "請把窗戶關起來，風有一點大。"),
        ("zh", "我朋友在海邊開了一家小小的咖啡店。"),
        ("zh", "你先坐下來，慢慢說，我在聽。"),
        ("zh", "昨天晚上的月亮又圓又亮，非常漂亮。"),
        ("zh", "妹妹抱著布娃娃睡著了。"),
        ("zh", "火車快要開了，趕快上車吧。"),
        ("zh", "老師讓我們把這首歌唱三遍。"),
        ("zh", "如果你累了，就早一點休息。"),
        ("zh", "他摸了摸貓的頭，貓就跑掉了。"),
        ("zh", "我不想放棄，再給我一次機會。"),
        ("zh", "桌子上放著一杯熱茶和幾本舊書。"),
        ("zh", "爸爸每個週末都會去爬山。"),
        ("zh", "這件衣服的顏色很適合你。"),
        ("zh", "別擔心，慢慢來就好，不用急。"),
        ("zh", "風把門吹開了，嚇了我一跳。"),
        ("zh", "我們一起把這個房間布置得很溫暖。"),
        ("zh", "飛機晚了四十分鐘才起飛。"),
        ("zh", "他說話的聲音很輕，像在唱歌。"),
        ("zh", "月底以前，我一定把報告寫完。")
    ]
    private struct Item: Encodable {
        let file, language, text: String
        let phones: [String]
        let frames: [Int64]
    }

    func testExport() async throws {
        let engine = try XCTUnwrap(ProcessInfo.processInfo.environment["ALIGNMENT_CORPUS"].flatMap { $0.isEmpty ? nil : $0 } ?? {
            throw XCTSkip("Corpus export is opt-in")
        }())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AlignmentCorpus/" + engine)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pair = engine.hasSuffix("1") ? 1 : 0
        let identity = try XCTUnwrap((0..<99).map { "corpus\($0)" }.first { VoiceDNA.hash($0) % 2 == pair })
        var items: [Item] = []
        for (i, line) in Self.lines.enumerated() where engine != "zonos" || i % 3 == 0 {
            let language = line.language == "en" ? "en-US" : "zh-TW"
            var pcm: [Int16] = [], phones: [String] = [], frames: [Int64] = []
            var text = line.text
            if engine == "zonos" {
                var context = SpeechContext()
                context.avatar = true
                let dna = VoiceDNA(identity: "companion.lumine", personality: nil, genome: nil)
                for try await chunk in ExpressiveVoice.shared.stream(line.text, language: language, dna: dna, speed: 1, context: context) {
                    if !chunk.continuation { text = chunk.text }
                    pcm += chunk.samples
                }
                for run in SpeechFrontend().prepare(text, language: language) { phones += run.phones.unicodeScalars.map(String.init) + [" "] }
            } else {
                let dna = VoiceDNA(identity: identity, personality: nil, genome: nil)
                for try await chunk in NeuralVoice.shared.stream(line.text, language: language, dna: dna) {
                    pcm += chunk.samples; phones += chunk.phones; frames += chunk.frames
                }
            }
            let file = String(format: "%02d.s16", i)
            try pcm.withUnsafeBytes { Data($0) }.write(to: folder.appendingPathComponent(file))
            items.append(Item(file: file, language: line.language, text: text, phones: phones, frames: frames))
        }
        try JSONEncoder().encode(items).write(to: folder.appendingPathComponent("index.json"))
    }
}
