import Foundation

// The trainer compiles this file too. Using lexical classes lets the CRF
// learn from invented words without needing the user's contact list.
enum ShieldTokens {
    struct Token:Sendable {
        let range:Range<Int>
        let value:String
        var feature:String
    }
    private enum Script { case han, kana, korean, latin, number, other, space }
    private static func script(_ c:Character) -> Script {
        guard let u = c.unicodeScalars.first else { return .other }
        if c.isWhitespace { return .space }
        if c.isWholeNumber && !c.isLetter { return .number }
        switch u.value {
        case 0x3400...0x9fff,0xf900...0xfaff,0x20000...0x323af: return .han
        case 0x3040...0x30ff,0xff66...0xff9f: return .kana
        case 0xac00...0xd7af: return .korean
        default: return c.isLetter ? .latin : .other
        }
    }

    static func read(_ text:String) -> [Token] {
        var tokens = [Token](), i = text.startIndex, offset = 0
        while i < text.endIndex {
            let start = i, type = script(text[i]), lower = offset
            func advance() {
                let next = text.index(after:i)
                offset += text[i..<next].utf16.count
                i = next
            }
            advance()
            if type == .space { continue }
            // Han and kana stay separate. Numbers stay together, including Arabic digits.
            if type == .latin || type == .number || type == .korean {
                while i < text.endIndex {
                    if script(text[i]) == type { advance(); continue }
                    if type == .latin, "'’״-".contains(text[i]) {
                        let next = text.index(after:i)
                        if next < text.endIndex, script(text[next]) == type { advance(); continue }
                    }
                    break
                }
            }
            let raw = String(text[start..<i])
            func append(_ value:String,_ range:Range<Int>) {
                tokens.append(Token(range:range,value:value,feature:feature(value,type)))
            }
            // Korean particles are outside the private span. Keep three-syllable
            // words intact since the last syllable can itself look like a particle.
            if type == .korean, let suffix = particles.first(where:{ raw.hasSuffix($0) && (raw.count >= 3+$0.count || raw.count > $0.count && (tokens.last?.value == "주식회사" || tokens.last?.feature == "digits") || Self.suffix.contains(String(raw.dropLast($0.count)))) }) {
                let split = offset-suffix.utf16.count
                append(String(raw.dropLast(suffix.count)),lower..<split)
                append(suffix,split..<offset)
            } else if type == .latin, raw == "Co", i < text.endIndex, text[i] == "." {
                advance()
                append("Co.",lower..<offset)
            } else { append(raw,lower..<offset) }
        }
        if tokens.contains(where:{ $0.feature == "han" || $0.feature == "surname" }) {
            markContext(&tokens)
        }
        return tokens
    }

    // Preserve lexical anchors but share evidence between otherwise unseen
    // characters near a legal suffix, town marker or numbered street.
    static let endings = ["股份有限公司","有限责任公司","株式会社","合同会社","有限公司","研究所","研究院","研究中心","基金會","基金会","協會","协会","工作室","事務所","出版社","製作所","集團","集团","銀行","银行","公司","財団","工房","書店","書局","商店","物流","大学","大學","病院","医院","醫院","工廠","工厂","學校","学校","中學","中学","小學","小学","協会","学院","學院","有限会社","商会","商店","工程行"]
    private static let endingsByStart = Dictionary(grouping:endings,by:{ $0.first! })
    private static let business = ["資訊","信息","數位","科技","网络","軟體","软件","貿易","贸易","設計","设计","建設","建设","食品","國際","国际","印刷","物流","传媒","工業","出版","文化","金融"]
    static let blockers:Set<String> = ["高興","高兴","高度","高樓","高楼","高山","高級","高级","黃色","黄色","黃金","黄金","王道","王國","王国","林立","林間","林间","森林","花朵","銀行","银行","單獨","单独","简单","簡單","馬路","马路","市場","市场","公司","城市","明天","上海","東京","東京都","北京","台北","臺北","中国","中國","日本","時間","时间","設計","设计","聯絡","联系","姓名","地址"]
    private static let syntax = Set("我你您他她它們们和的了吧也都要不要又嗎吗有就剛刚還还給给將将是請请找到從从去在與与向轉转寄叫問问再來来把很對对讓让後后已能代用替回與幫帮於于靠近說说先為为交住進进把被去下上那這这個个")
    private static func markContext(_ tokens:inout [Token]) {
        let values = tokens.map(\.value)
        let japanese = values.contains { $0.first.map(script) == .kana }
        for i in values.indices {
            guard let c = values[i].first, script(c) == .han else { continue }
            if japanese && tokens[i].feature == "surname" { tokens[i].feature = "han" }
            if syntax.contains(c) && !japanese { tokens[i].feature = "grammar" }
            let pair = values[i...].prefix(2).joined()
            if blockers.contains(pair) {
                tokens[i].feature = "commonHan"
                if i+1 < tokens.count { tokens[i+1].feature = "commonHan" }
            }
        }
        for i in values.indices {
            let word = values[i]
            guard let c = word.first, script(c) == .han else { continue }
            let street = "街路道巷町".contains(c) && i+1 < tokens.count &&
                (tokens[i+1].feature == "digits" || "一二三四五六七八九十".contains(values[i+1]))
            let ending = endingsByStart[c]?.first { value in
                values[i...].prefix(value.count).joined() == value
            }
            guard street || ending != nil else { continue }
            var boundary = i
            if let ending {
                if tokens[i].feature == "firm" { continue }
                for j in i..<min(i+ending.count,tokens.count) { tokens[j].feature = "firm" }
                if i >= 2 && business.contains(values[(i-2)..<i].joined()) {
                    boundary -= 2
                    tokens[i-2].feature = "trade"
                    tokens[i-1].feature = "trade"
                }
            }
            if boundary >= 2, values[(boundary-2)..<boundary].allSatisfy({ $0.first.map(script) == .han }) {
                tokens[boundary-2].feature = street ? "roadStem" : "firmStem"
                tokens[boundary-1].feature = street ? "roadStem" : "firmStem"
            }
        }
    }

    static let particles = ["한테서","이었어요","예요","에게서","입니다","에서","한테","에게","으로","까지","부터","께","이","가","은","는","을","를","의","에","와","과","도","랑","만"]
    static let families = Set("趙赵钱錢孙孫李周吴吳郑鄭王冯馮陈陳褚卫衛蒋蔣沈韩韓杨楊朱秦尤许許何吕呂施张張孔曹严嚴华華金魏陶姜戚谢謝邹鄒喻柏水窦竇章云雲苏蘇潘葛奚范彭郎鲁魯韦韋昌马馬苗凤鳳花方俞任袁柳鲍鮑史唐费費薛雷贺賀倪汤湯滕殷罗羅毕畢郝邬鄔安常乐樂于傅皮卞齐齊康伍余元顾顧孟平黄黃穆萧蕭尹姚邵汪祁毛禹狄米贝貝明臧计計成戴宋茅庞龐熊纪紀舒屈项項董梁杜阮蓝藍闵閔席季麻强強贾賈路娄婁江童颜顏郭梅盛林钟鍾徐邱骆駱高夏蔡田樊胡凌霍万萬卢盧莫房解应應丁邓鄧单單洪包左石崔龚龔程邢裴陆陸荣榮翁荀甄封芮储儲段巫乌烏焦巴谷車车侯全秋仲宫宮宁寧仇甘厉厲武刘劉景詹叶葉黎乔喬龙龍廖温溫庄莊晏柴翟向易游覃佟練练尉談谈貢贡卓文邊边裘連连池晁滿满宗關关索皋諸诸杭邰柯賴赖聶聂付耿閻阎曾譚谭於錦闞阚藺蔺闕阙甯冉肖佘簡简苑蒲茆曲饒饶湛遲迟荊荆辛岳虞叢丛涂牛隋祝宣尚查缪繆商桂訾匡郁聞闻危鄺邝麥麦白鄢古丘歐欧栗符申習习粟寇沐鐘凃刁桑靳昝閆闫井魚鱼管庾範冷祖慕姬伊菅廉粱蘭兰楚南庹瞿代晉晋敖冼伏保艾卜羿蒙堵冀欒栾薄鞠麴神戈宓隗沙嵇雍胥家羊")
    private static let hanMarkers = Set("路街道巷弄段號号楼樓棟栋区區市県縣县町村丁目番地株式会社合同有限责任責團团集科技公司工作室設设计計究研院基金會会協协中心社局店出版本所工房製作財教育校銀行银行物流實实業业")
    static let koreanDouble:Set<String> = ["남궁","황보","제갈","선우","독고","사공","서문","동방"]
    static let koreanFamilies = Set("김이박최정강조윤장임한오서신권황안송전고문손양명남배차진민나유류홍백채심곽허노맹탁은설단소하지우방공현함변염여추도엄성천구마길원태왕라옥제석피빈위주")
    private static func words(_ s:String) -> Set<String> { ShieldLexicon.words(s) }
    private static let suffix = words("Ltd Ltda LLC Inc Inc. corp co co. group labs systems academy school college university hospital clinic bank studio studios foundation institute association logistics GmbH AG KG Verlag Stiftung Verein BV NV Vereniging SARL SAS SA SL SRL SpA SASU PLC LLP GmbH&Co 재단 건설 연구소 출판사 협회 그룹 주식회사 학교 대학교 병원 은행 בע״מ")
    private static let prefix = words("Institut Instituto Istituto Instituut École Schule Escuela Colegio Scuola Escola Basisschool مدرسة مستشفى بنك Fondation Fundación Fondazione Fundação Stichting Association Asociación Associazione Associação Atelier Taller Officina Oficina Groupe Éditions société grupo empresa compagnie museo شركة مؤسسة جمعية معهد مجموعة جامعة مركز مصنع חברת מכון עמותת קבוצת קרן אוניברסיטת מרכז")
    private static let routes = words("street road lane avenue drive boulevard way place court terrace parkway st ave rd ln rue chemin allée quai impasse avenue route calle plaza paseo avenida camino vía via corso piazza viale largo rua travessa alameda estrada praça شارع طريق زقاق ميدان רחוב דרך סמטת שדרות")
    private static let ends = ["straße","strasse","platz","allee","weg","ring","gasse","ufer","damm","straat","laan","plein","kade","gracht","dijk","singel","steeg","pad"]
    private static let links = words("de la du des del da das di do dos le les van von der den el al della d' et y und &")
    private static let titles = words("mr mrs ms dr mme m frau herr señor señora sr sig 씨 님 선생님 الأستاذ السيدة السيد מר גברת")
    private static let calendar = words("""
    Monday Tuesday Wednesday Thursday Friday Saturday Sunday Week Weekend Easter Christmas Halloween Thanksgiving Holiday Holidays Birthday Morning Evening Night Hello Happy Year Day Sale Update
    Lundi Mardi Mercredi Jeudi Vendredi Samedi Dimanche Année Pâques Dimanche Nuit Noël Matin
    Montag Dienstag Mittwoch Donnerstag Freitag Samstag Sonntag Morgen Weihnachten Ostern Abend Tag Jahr
    Lunes Martes Miércoles Jueves Viernes Sábado Domingo Año Días Navidad Lunedì Martedì Mercoledì Giovedì Venerdì Sabato Domenica Anno Natale Pasqua
    Segunda Terça Quarta Quinta Sexta Feira Natal Tarde Dia Ano Maandag Dinsdag Woensdag Donderdag Vrijdag Zaterdag Zondag Kerst Pasen Feestdagen
    """)
    private static let product = words("pro max mini plus ultra air lite hd xl app")
    private static let cues = words("name contact recipient author patient owner nome prénom nom naam nombre ansprechpartner 담당자 이름 수신인 اسم باسم مع إلى عند السيد أخبر قابل اتصل أبلغ لدى من עבור עם את שם מאת אל אצל")
    private static let arabicStops = words("أمس صباحا غدا هنا هناك اليوم هذا الآن على في من إلى لقد قبل بعد حتى يرجى هو هي قرب فقط أمام عند بين تم جديد لدى شكرا حول هل عن كان إلى وصلت صباح اليوم")
    private static let hebrewStops = words("היום מחר אתמול תודה בבקשה של ליד מול עכשיו כבר לא כן עד יש על רק עוד לפני אחרי גם זה זאת כאן שם אצל")
    private static let common = words("I a an the to we in on it he she you they who at please from will mark rose new good dear hi hello thanks can this my our for is if by am as or no how je un une les le au en il sie er ich der das wir im am bei ein eine von mit an zu den die für aus ist es hat was bitte ich el los las por al que la un o a um uma do na em com da no von ik het een de op in van met per al il è ho da di mi del")
    private static func feature(_ raw:String,_ type:Script) -> String {
        guard let first = raw.first else { return "other" }
        switch type {
        case .han:
            if hanMarkers.contains(first) { return raw }
            if families.contains(first) { return "surname" }
            return "請请找問问給给是向和有與与說说從从到在了把的先生成女老師师小姐收件人住址名負责負責寄送轉转聯联絡联系去由要來来回地址為为我他她很高興兴黃色色道立新再通知打電电话話叫幫帮謝谢寫写交班您好見见今天早上明天這这家変更様君宛担当者名前".contains(first) ? raw : "han"
        case .kana: return raw
        case .number: return "digits"
        case .korean:
            if raw == "주식회사" { return "corporation" }
            if suffix.contains(raw) { return "companyEnd" }
            if titles.contains(raw) { return "title" }
            if cues.contains(raw) { return "personCue" }
            if particles.contains(raw) { return "particle" }
            if raw.hasSuffix("로") || raw.hasSuffix("길") { return "streetEnd" }
            if (raw.count == 3 && koreanFamilies.contains(first) || raw.count == 4 && koreanDouble.contains(String(raw.prefix(2)))) && !raw.hasSuffix("요") { return "koreanName" }
            return "korean"
        case .latin:
            let word = raw.lowercased()
            if suffix.contains(word) { return "companyEnd" }
            if prefix.contains(word) && !first.isLowercase { return "companyStart" }
            if routes.contains(word) { return "street" }
            if links.contains(word) { return "link" }
            if titles.contains(word) { return "title" }
            if calendar.contains(word) { return "calendar" }
            if product.contains(word) { return "product" }
            if cues.contains(word) { return "personCue" }
            if common.contains(word) { return "function" }
            if word.count > 5 && ends.contains(where:word.hasSuffix) { return "streetEnd" }
            if ShieldLexicon.given.contains(word), !ShieldLexicon.ambiguous.contains(word) { return "given" }
            if let u = raw.unicodeScalars.first {
                if (0x590...0x5ff).contains(u.value) { return hebrewStops.contains(word) ? "stop" : "hebrew" }
                if (0x600...0x6ff).contains(u.value) { return arabicStops.contains(word) ? "stop" : "arabic" }
            }
            if first.isUppercase { return raw.dropFirst().contains(where:\.isUppercase) ? "caps" : "capital" }
            return "lower"
        default: return raw
        }
    }
}
