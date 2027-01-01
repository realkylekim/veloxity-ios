import Foundation
import NaturalLanguage

extension ShieldDetector {
    private static let boundary = try! NSRegularExpression(pattern:
        #"地圖上|地图上|代表|前往|經過|经过|附近|位於|位于|改成|轉交|转交|抄送|送往|找找|來自|来自|聯絡|联系|通知|抵達|抵达|預約|预约|任職|任职|合作|搬家|拜訪|拜访|拿到|經由|经过|交付|聯繫|联系|到達|到达|寄往|查查|拜託|拜托|地址|下車|下车|工作於|那家|這家|这家|一家|我們|我们|昨晚|今天|明天|昨天|刚刚|剛剛|[在到往從从向去給给和與与送寄找問问讓让請请找叫於由為为是的了說说把跟轉转經经幫帮替改填寫写放供靠過过見见被將将派搬]"#)
    static func hanTail(_ v:String) -> String {
        let ns = v as NSString
        let matches = boundary.matches(in:v,range:NSRange(location:0,length:ns.length))
        guard let cut = matches.last(where:{ NSMaxRange($0.range) <= ns.length-3 }) else { return v }
        return ns.substring(from:NSMaxRange(cut.range))
    }

    private static let hanOrg = try! NSRegularExpression(pattern:
        #"[\p{Han}々ァ-ヿ]{1,22}?(?:股份有限公司|有限責任公司|有限责任公司|有限公司|株式会社|合同会社|有限会社|公司|工作室|事務所|事务所|基金會|基金会|協會|协会|協会|銀行|银行|大學|大学|學院|学院|中學|中学|小學|小学|学校|學校|高校|高中|診所|诊所|醫院|医院|病院|研究所|研究院|研究中心|集團|集团|出版社|製作所|財団|財團|财团|書局|工房|書店|商店|商會|商会|工廠|工厂|物流(?!公司|有限)|工程行)"#)
    private static let jpPrefix = try! NSRegularExpression(pattern:
        #"(?:株式会社|合同会社|有限会社|一般社団法人|公益財団法人|学校法人)[\p{Han}々ァ-ヿA-Za-zー]{2,20}"#)
    private static let hanRun = try! NSRegularExpression(pattern:#"[\p{Han}々]+"#)
    private static let honor = try! NSRegularExpression(pattern:
        #"([\p{Han}々]{1,6})\h*(?:先生|小姐|女士|太太|老師|老师|醫生|医生|醫師|医师|教授|同學|同学|經理|经理|主任|律師|律师|博士|大夫|さん|さま|くん|ちゃん|様|氏|君|殿|社長|部長|先輩)"#)
    private static let jpFull = try! NSRegularExpression(pattern:
        #"([\p{Han}々]{1,3}\h+[\p{Han}々]{1,3}|[\p{Han}々]{1,3}[ぁ-ん]{2,4}?)(?=さん|ちゃん|くん|さま|様|氏|先生)"#)
    private static let jpTime = ["今日","明日","昨日","先週","来週","今朝","今夜","今度","午後","午前","先日","本日","早速"]
    private static let koOrg = try! NSRegularExpression(pattern:
        #"(?:주식회사|유한회사|사단법인|재단법인)\h*[가-힣A-Za-z]{2,14}?(?=(?:에서|에게|으로|은|는|의|에|와|과|이|가|을|를|도)?(?![가-힣]))"#)
    private static let koSuffix = try! NSRegularExpression(pattern:
        #"[가-힣A-Za-z]{2,14}\h*(?:주식회사|유한회사|그룹|건설|협회|재단|연구소|출판사|은행|병원|대학교|대학|초등학교|중학교|고등학교|학교|학원|스튜디오|전자|물산|산업|법인)"#)
    private static let koreanWord = try! NSRegularExpression(pattern:
        #"(?<![가-힣])([가-힣]{1,4}?)(?:(?:\h*(?:선생님|교수님|박사님|대표님|과장님|부장님|씨|님))|(?:한테서|에게서|한테|에게|께서|입니다|이라고|예요|이에요|이랑|씨|랑|과|와|도|이|가|은|는|을|를|의|께|만)?(?![가-힣]))"#)

    private static let japanese = Set("""
    佐藤 鈴木 高橋 田中 伊藤 渡辺 山本 中村 小林 加藤 吉田 山田 佐々木 山口 松本 井上 木村 林 斎藤 清水 山崎 森 池田 橋本 阿部 石川 山下 中島 前田 藤田 後藤 岡田 長谷川 村上 近藤 石井 斉藤 坂本 遠藤 青木 藤井 西村 福田 太田 三浦 岡本 松田 原田 中川 中野 小川 竹内 金子 和田 中山 石田 上田 森田 小島 柴田 酒井 工藤 横山 宮崎 宮本 内田 高木 安藤 谷口 大野 丸山 今井 高田 藤原 武田 杉山 増田 小野 小山 大塚 平野 菅原 久保 千葉 岩崎 桜井 櫻井 木下 松井 野口 松尾 菊地 渡部 大西 杉本 新井 浜田 齋藤 齊藤 水野 島田 市川 古川 小松 河野 高野 吉川 山内 西田 西川 菊池 北村 五十嵐 田村 川口 岩田 服部 中田 関 中西 東 山岸 森本 飯田 本田 江口 大橋 平田 吉村 土屋 大久保 小泉 松岡 川崎 田口 宇野 吉岡 馬場 辻 村田 石原 中井 野村 片山 中谷 福島 藤本 星野 望月 松下 岩本 川上 尾崎 大谷 黒田 永井 白石 荒木 萩原 浅野 大島 内藤 安田 渡邊 渡邉 山﨑 髙橋 伊東 原 岡 岸 南 森下
    """.split(separator:" ").map(String.init))
    private static let compound = Set("歐陽 欧阳 司馬 司马 上官 諸葛 诸葛 夏侯 皇甫 慕容 司徒 司空 東方 东方 令狐 宇文 長孫 长孙 南宮 南宫 公孫 公孙".split(separator:" ").map(String.init))
    static let koCommon = ShieldLexicon.words("그리고 하지만 정말 오늘 내일 지금 저는 제가 이거 이번 우리 여행 시장 이름 사랑 가게 약속 좋다 노란색 하늘색 선생 사람 한글 한국 서울 사진 주소 오전 오후 친구 전화 학교 주말 손님 잠시 날씨 아침 문의 시간 가족 회사 김치 한국어 일본어 중국어 영어 한국인 한여름 시간표 한동안 이야기 이메일 안내문 안녕하세요 한국말 사진을 요즘은 이번엔 하지만 인터넷 이따가 이렇게 하세요 좋아요 아주 오늘은 이름은 이거는 약속이 어제는 조금만 아직 하는 모든 하면 이제 하루 커피")
    static let commonHan = ShieldTokens.blockers.union(ShieldLexicon.words("""
    麻煩 麻烦 紀錄 记录 安靜 安静 季節 季节 連接 连接 黃河 黄河 白色 白天 藍色 蓝色 綠色 绿色 黑色 王子 王者 王朝 王室 金色 金融 金牌 金屬 金属 高速 高鐵 高铁 高溫 高温 高中 高度 高原 高雄 高空 高價 高价 高手 高達 高达 低溫 馬上 马上 馬車 马车 林中 林木 花園 花园 花店 周末 週末 周圍 周围 星期 時間 时间 方才 方言 方向 方便 李子 李白 鄭重 郑重 張開 张开 陳述 陈述 文化 家庭 家人 家裡 家里 南方 北京 南京 天津 上海 臺灣 台湾 香港 韓國 韩国 日本 大阪 京都 北海道 中國 中心 中文 平安 安全 明白 明年 明晚 明早 明日 明確 明确 成功 成本 成立 溫度 温度 溫暖 温暖 容易 以前 工作 工作日 時候 时候 姓名 曾經 曾经 早上 中午 下午 上午 晚上 明星 林業 林业 夏天 秋天 田野 田園 田园 電話 电话 銀行 银行 資料 资料 傳送 传送
    """))
    static let notName = Set("名日駅館所場先番号欄願中後前時分回用係者店事会議道市県区町課室線題物費代円品語力方申書金週月年買")
    private static let syntax = Set("我你您他她它們们和的了吧也都要不嗎吗有就剛刚還还給给將将是請请找到從从去在與与向轉转寄叫問问再來来把很對对讓让後后已能代用替回幫帮住靠說说先為为交進进被去下上那這这个個好拿值派發发寫写收傳传見见看買买送等會会啦呢啊得過过補补調调可想做順顺打吃跑去昨天週路街巷號号樓楼師师生女姐")
    static func eastern(_ s:String,_ add:(ShieldKind,NSRange,Int)->Void) {
        let ns = s as NSString
        var offset = 0
        for row in s.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline) {
            defer {
                offset += row.utf16.count
                if row.endIndex < s.endIndex { offset += s[row.endIndex].utf16.count }
            }
            guard row.unicodeScalars.contains(where:{ $0.value >= 0x3040 && $0.value <= 0xd7af }) else { continue }
            let line = String(row), jp = row.unicodeScalars.contains { (0x3040...0x30ff).contains($0.value) }
            func emit(_ k:ShieldKind,_ r:NSRange,_ strength:Int) { add(k,NSRange(location:r.location+offset,length:r.length),strength) }
            // Leading indentation is outside the first word.
            let prose = line.drop(while:\.isWhitespace)
            let indent = line[..<prose.startIndex].utf16.count
            let input = String(prose)
            let tokenizer = NLTokenizer(unit:.word)
            tokenizer.setLanguage(jp ? .japanese : row.unicodeScalars.contains(where:{ (0xac00...0xd7af).contains($0.value) }) ? .korean : .simplifiedChinese)
            tokenizer.string = input
            var starts = [Int:Int]()
            tokenizer.enumerateTokens(in:input.startIndex..<input.endIndex) { range,_ in
                let r = NSRange(range,in:input)
                starts[r.location+indent] = r.length
                return true
            }
            scan(koOrg,line) { r,v in
                let stem = String(v.split(separator:" ").last ?? "")
                if !["직원","대표","담당자","주소","사장","이름","회장","본사","연락처","앞","근처"].contains(stem) {
                    emit(.organization,r,86)
                }
            }
            scan(koSuffix,line) { r,v in
                if let head = v.split(separator:" ").first, koCommon.contains(String(head)) { return }
                emit(.organization,r,84)
            }
            scan(koreanWord,line) { r,v in
                guard let first = v.first, ShieldTokens.koreanFamilies.contains(first), starts[r.location] != nil,
                      !koCommon.contains(v) else { return }
                let next = NSMaxRange(r)+offset
                let suffix = ns.substring(with:NSRange(location:next,length:min(6,ns.length-next))).trimmingCharacters(in:.whitespaces)
                let title = ["씨","님","선생님","교수님","과장님","부장님","대표님","박사님","한테","에게","께서","입니다"].contains(where:suffix.hasPrefix)
                let count = ShieldTokens.koreanDouble.contains(String(v.prefix(2))) ? 4 : 3
                if koCommon.contains(v + String(suffix.prefix(1))) { return }
                if title || v.count == count && !"다요해은는을를의에로색서도고면만엔".contains(v.last!) {
                    emit(.person,r,title ? 81 : 55)
                }
            }
            scan(jpPrefix,line) { r,_ in emit(.organization,r,86) }
            scan(hanOrg,line) { r,v in
                let value = jp ? v : hanTail(v)
                guard value.count >= 4, !["附近","一家","這家","这家","我們","我们","那家","今天","去過","去过"].contains(String(value.prefix(2))) else { return }
                emit(.organization,NSRange(location:NSMaxRange(r)-value.utf16.count,length:value.utf16.count),84)
            }
            if jp {
                scan(jpFull,line) { r,v in
                    for size in (1...3).reversed() where size < v.count {
                        let family = v.prefix(while:{ !$0.isWhitespace && ($0.unicodeScalars.first?.value ?? 0) > 0x309f })
                        guard family.count >= size, japanese.contains(String(family.suffix(size))) else { continue }
                        let trim = family.dropLast(size).utf16.count
                        emit(.person,NSRange(location:r.location+trim,length:r.length-trim),83)
                        break
                    }
                }
            }
            scan(honor,line) { r,v in
                var name = v
                if jp, let time = jpTime.first(where:v.hasPrefix), v.count > time.count {
                    name = String(v.dropFirst(time.count))
                } else if !jp && v.count > 1 && !compound.contains(String(v.prefix(2))) {
                    let chars = Array(v)
                    if let index = chars.indices.first(where:{ chars.count-$0 <= 4 && compound.contains(String(chars[$0...].prefix(2))) }) {
                        name = String(chars[index...])
                    } else if let index = chars.indices.first(where:{ chars.count-$0 <= 3 && ShieldTokens.families.contains(chars[$0]) && (!syntax.contains(chars[$0]) || $0 == chars.count-1) }) {
                        name = String(chars[index...])
                    } else if !japanese.contains(v) { return }
                }
                guard let first = name.first, name.count <= 5, name.count > 1 || jp || ShieldTokens.families.contains(first),
                      !commonHan.contains(name), !["皆","お客","客","母","父","兄","姉","会社","店","本屋","患者","子供","奥"].contains(name) else { return }
                emit(.person,NSRange(location:NSMaxRange(r)-name.utf16.count,length:name.utf16.count),82)
            }
            scan(hanRun,line) { r,v in
                if jp || (3...5).contains(v.count) && japanese.contains(String(v.prefix(2))) {
                    guard (2...5).contains(v.count), !commonHan.contains(v), !ShieldTokens.endings.contains(where:v.hasSuffix) else { return }
                    let known = japanese.contains(String(v.prefix(2))) || japanese.contains(String(v.prefix(3))) || japanese.contains(String(v.prefix(1)))
                    guard let size = starts[r.location], size < r.length else { return }
                    let next = offset+NSMaxRange(r)
                    let tail = ns.substring(with:NSRange(location:next,length:min(4,ns.length-next)))
                    let particle = tail.first.map { "はがをにとのでへも、。".contains($0) || $0.isWhitespace } ?? true
                    // A split kanji run can be an unfamiliar name. Avoid treating
                    // a weekday, a form label or a verb stem as a person.
                    if let last = v.last, !notName.contains(last) && (known || v.count >= 3 && particle && size <= 2) {
                        emit(.person,r,known ? 74 : 52)
                    }
                    return
                }
                let chars = Array(v)
                var start = r.location
                for i in chars.indices {
                    defer { start += chars[i].utf16.count }
                    guard i+1 < chars.count, let size = starts[start], !syntax.contains(chars[i]) || "向于周".contains(chars[i]) else { continue }
                    let pair = String(chars[i...i+1])
                    let family = compound.contains(pair) ? 2 : 1
                    // 家 is in the old list of surnames, and in every second sentence as "home".
                    guard family == 2 || ShieldTokens.families.contains(chars[i]) && chars[i] != "家", !commonHan.contains(pair),
                          size == family || size == 3, !syntax.contains(chars[i+1]) || family == 2 else { continue }
                    let previous = i == 0 || syntax.contains(chars[i-1]) || "連连通告跟喊約约託托由叫煩烦對对同邀見见致謝谢認认陪接".contains(chars[i-1])
                    if i > 0 && "這这那".contains(chars[i-1]) { continue }
                    let end = i+family
                    guard end < chars.count else { continue }
                    var count = family+1
                    if end+1 < chars.count, !syntax.contains(chars[end+1]),
                       starts[start+family+1,default:1] <= 1 { count += 1 }
                    let stop = i+count
                    guard previous || size == 3 || stop == chars.count && count >= 3,
                          stop == chars.count || syntax.contains(chars[stop]) || starts[start+count,default:0] > 1 else { continue }
                    let name = String(chars[i..<stop])
                    guard !commonHan.contains(name), !ShieldTokens.endings.contains(where:name.hasSuffix) else { continue }
                    emit(.person,NSRange(location:start,length:name.utf16.count),76)
                }
            }
        }
    }
}
