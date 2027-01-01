import Foundation
import NaturalLanguage
import XCTest
@testable import Veloxity

// Hand-annotated before fitting. Brackets fix both boundaries, even for repeated words.
// Each section ends with eight all-negative inputs, scored in the same pass.
final class ShieldNamesTests:XCTestCase {
    static let examples = """
    @zh-Hant
    雨停再請{佟霧禾}下樓吧。
    {穆岑}剛把舊鑰匙還我了。
    主旨：和{龔翊棠}調班
    🎏 代領人是{尹榆熙}，記得帶章。
    // {翟霽}補上了缺的欄位
    這束花留給{祁雲霏}好嗎？
    連{喬星沅}都沒聽說過耶
    [霧盞印刷有限公司]的樣張收到了嗎？
    確認一下，贊助單位改成[拾潮基金會]了。
    據說[棕櫚角工作室]這季休息
    收據抬頭請填[橘坡設計股份有限公司]
    展場旁那家[稜光書局]還開著。
    合作筆記｜[絨浪協會]｜春季
    搬到<斜月路73號>之後安靜多了
    外送改放<舊磚街16巷8號>門口。
    <冬葵路三段52號>有電梯嗎？
    司機說定位在<柔沙街97號>。
    備用據點（<曉泉路28號5樓>）
    {練初霖}代表[潮笛科技有限公司]出席。
    到<栗霞街66號>找{游苔羽}就行。
    看到黃色的花真高興。
    高樓林立，走路才是王道。
    台北到台南還有票嗎？
    週五換新手機殼。
    // 這行只做格式檢查
    海霧 Pro 2 充電很快。
    公司名稱留白可以嗎？
    請看第32頁的地址欄。
    @zh-Hans
    昨晚碰见{郝舟屿}，聊了半天。
    {贺柳澄}不吃辣，单独装一盒。
    评审表里漏掉了{段青砚}。
    轮到{温岫}拿快递啦
    有谁能替{邹萤川}值夜班？
    {薛曦竹}老师发过来的图糊了
    备注一下：转交{裴暮笛}
    这是[雾桥物流有限公司]开的票。
    [蓝茧研究院]向我们借走了样机。
    对账对象改为[飞榛传媒集团]
    查查[墨苇出版社]那批货到哪儿了
    // 仅供[银岸工作室]内测
    邮件抄送了[阔叶公益基金会]。
    地图上<回帆路203号>标错了。
    取件去<流金街57号>，别跑空。
    我住在<芦汀路14号2栋>隔壁。
    ✉ 寄往<繁霜巷91号>
    <云礁街82号>后面有个小门。
    [铜雀湾科技有限公司]那边派{阮水遥}来。
    请{倪洄}顺路去<百穗路35号>。
    今天很高兴见到大家。
    黄色配蓝色，简单才是王道。
    楼宇林立的街区
    从杭州坐车到上海
    这个产品叫轻舟 Max。
    发票上不要填姓名。
    表格有48行。
    路边没地方停车。
    @ja
    {霧浦澪乃}さんにも切符を渡したよ。
    当番は{柊坂夕理}で合ってる？
    {鷺峰紬}が傘を忘れたらしい。
    また{舟庭朔也}くんと登る予定です。
    署名欄だけ{硝野灯}に直して。
    例の件、{藍瀬弦}先生なら知ってるよ
    // 修正した人は{朝凪結帆}
    [株式会社琥珀舟]から見本が届いた。
    請求先を[薄羽製作所]に変更願います。
    [星織出版株式会社]の本を探しています。
    このロゴは[波紋工房]のものです。
    来週は[合同会社雨燕]へ伺う。
    協賛：[砂時計文化財団]
    鍵なら<絹雲町3丁目8番2号>にあるよ。
    <凪坂町7-16>まで歩けるかな？
    返送は<水鞠町42番地>へどうぞ。
    集合場所が<石笛町2丁目5番9号>になった。
    メモ：<葉舟町6-3-8> 裏口
    {笹岸琴葉}様宛で[白泡株式会社]へ送った。
    <綿丘町11番地>で{琴倉碧}と待つ。
    大阪から京都まで何分？
    来週の月曜日にしよう。
    気分が高まるね。
    黄色い傘が欲しい。
    王道の作り方を試した。
    会社名は未定です。
    青空ミニを二台買った。
    // 住所の数字を消す
    @ko
    {설이담} 씨도 신청했대요.
    이번엔 {탁아람} 님께 여쭤봐요.
    손님 명단에 {은새벽} 추가 부탁해요.
    {곽루온}이 보낸 사진 봤어?
    급하면 {남궁솔비}한테 전화해.
    // 수정한 사람은 {맹해솔}
    내 짝은 {류다봄} 선생님이야.
    [여울빛 재단] 덕분에 마쳤어요.
    내일 [주식회사 파도별] 방문 예정
    견적서는 [새벽숲 건설] 앞으로 끊어 주세요.
    [바람결 연구소]에서 답장이 왔다.
    거래처가 [다래문 출판사] 맞나요?
    [도토리길 협회] 소식도 궁금해.
    버스가 <노을샘로 83> 앞에 서요.
    <구름숲길 21> 근처로 이사했어요.
    반송지는 <초롱별로 52번길 9>입니다.
    짐은 <두빛로 47>에 뒀어.
    찾아오는 길 👇 <서리골길 116>
    [한낮달 주식회사] 담당자가 {소라겸} 씨야.
    {단이슬} 님과 <물비늘로 29>에서 만나요.
    서울에서 부산으로 가요.
    노란색도 예쁘네요.
    오늘은 정말 기분이 좋아.
    길 건너에 있어요.
    이름은 적지 마세요.
    달빛 프로 4를 샀어요.
    회사에 늦겠어.
    // 날짜는 숫자로 입력
    @en
    When the lift broke, {Jessa Wrenwick} took the stairs.
    {Tovan Quilby} keeps the spare fob.
    Wasn't it {Irie Frostmere} who fixed that?
    📬 Attention of {Celyn Hartgrove}, please.
    // Ask {Perrin Doveshaw} why this retries
    wedding list + {marnie glennox}
    Bring {Lysa O'Vell} along if there's room.
    There's a crate here for [Kestrel Puddle Ltd].
    We owe [Brackenwheel Studio] a refund.
    [Clay Finch Foundation] paid for the fence.
    Hearing postponed at [Duckglass Institute].
    Could [Morrowfern Logistics LLC] collect it instead?
    Supplier on record — [Spindle Orchard Co.]
    Walk past <471 Inkberry Lane> and turn left.
    They auctioned <96 Hollowfern Road> yesterday.
    Lost near <12 Tin Clover Street> 😓
    Gate code for <87 Thistlequay Avenue> expires tonight.
    Look upstairs at <19 Pebblewick Drive>, flat B.
    {Daro Winsill} left [Pearcloud Labs] in June.
    If {Noemi Raincroft} calls, redirect to <206 Reedmint Way>.
    Rose petals fell on the table.
    Mark the box with a cross.
    Will it rain in London?
    The price rose by 14 percent.
    Try the DriftPod Mini on silent.
    New York to Boston, one way.
    // Mark all rows as read
    Our board meets on Black Friday.
    @fr
    Si tu croises {Léonie Brumelac}, préviens-moi.
    {Éloi Vernesel} garde le double des clés.
    Le badge de {Maëlle Rocquive} est cassé.
    On fête le départ de {Rémi Hautbrin} jeudi.
    // Relire avec {Inès Chantepré} demain
    c'est {lison perleval} qui régale !
    Réservation au nom de {Solal Dunefoy}.
    [Atelier Pommeverre] referme ses portes.
    Le virement vers [Brise Amarante SARL] a échoué.
    Vous connaissez [Fondation Neigebleue] ?
    Dossier transmis hier à [Cime Ronde SAS].
    Message vocal laissé chez [Institut Lunecreuse].
    Les vélos de [Plume Galet Association] sont prêts.
    Va jusqu'au <52 rue des Ormes Gris> à pied.
    Les travaux au <8 avenue Mireflot> sont finis.
    <93 boulevard Cerisombre>, côté cour.
    Il pleut encore au <14 chemin du Vent Roux> ?
    Rendez-vous décalé au <67 rue Pétale>.
    {Joane Valdoux} siège à [Craie Vive SA].
    Pour {Loup Sabloret}, déposer au <22 place Sève>.
    La rose est jaune.
    Paris sous la pluie !
    Je suis à Nice pour le week-end.
    Le Ventilo Plus coûte cher.
    Marque la page du livre.
    Lundi matin si possible.
    // effacer le nom du fichier
    Quel est le numéro de rue ?
    @de
    Hat {Merle Flusskamm} schon zugesagt?
    {Arved Nebelkrug} wartet vor der Tür.
    Das Fahrrad gehört {Jette Waldlot}.
    Für den Notfall bitte {Ole Kiesmond} wecken.
    // Laut {Finja Tauberg} reicht das aus
    morgen mit {levin tauholz} schwimmen
    Ich springe für {Enna Dornbach} ein.
    [Krümelstern GmbH] hat den Zuschlag.
    Die Rechnung geht diesmal an [Kiesel Fink AG].
    Wir leihen den Bus von [Wolkentau Verein].
    Nachfrage bei [Birkenwelle Verlag] läuft.
    Anbei das Angebot der [Fjordkrone KG].
    Wer betreut [Zimtfeder Stiftung] inzwischen?
    Hinter der <Drosselhalmstraße 43> wird gebaut.
    <Flaumweg 24> ist der Hintereingang.
    Bitte gegenüber vom <Nebelring 102> warten.
    Das Paket liegt jetzt am <Kürbisplatz 5>.
    Standort laut App — <Farnuferallee 79>
    {Malte Kranichrot} gründete [Kornwolke GmbH].
    Bei <Eisvogelweg 13> holt uns {Sina Wiesenlot} ab.
    Der Morgen war schön.
    Von Berlin nach Hamburg bitte.
    Gelbe Rosen im Garten
    Die neue Uhr heißt Klappstern Pro.
    Guten Tag zusammen!
    Im Mai fallen zwei Termine aus.
    // Namen hier nicht speichern
    Bitte die Straße überqueren.
    @es
    Al final vino {Elia Marbruna} sola.
    {Teo Riscoval} dejó aquí la mochila.
    ¿Has vuelto a saber de {Naira Soltrigo}?
    La plaza de {Berto Lunafiel} queda libre.
    // Lo revisó {Inés Claravía} ayer
    también falta {lía nuberra} en la foto
    Esta taza es para {Gael Torreluz}.
    [Fundación Juncorojo] pagó la entrada.
    El recibo lo emitió [Faro Ciruela SL].
    Falta una firma de [Instituto Vientoalto].
    Me ofrecieron prácticas en [Bruma Coral SA].
    Ojo con el pedido de [Asociación Piedralila].
    Se aplazó la visita a [Taller Naraniebla].
    Nos perdimos cerca de <Calle Surcoclaro 34>.
    <Avenida Luna Fría 9> queda lejos del tren.
    Te dejo las botas en <Plaza del Mirlo 17>.
    La mudanza a <Paseo Cobre 78> sale cara.
    Punto de recogida 📦 <Calle Brezomar, 62>
    {Yago Pinarroca} ahora dirige [Alba Trébol SL].
    Busca a {Vera Dulceval} por <Calle Vidriosa 4>.
    La rosa se secó.
    ¿Madrid o Barcelona?
    Marca la opción azul.
    Prueba Brillo Max sin coste.
    El lunes voy al banco.
    // quitar la dirección antes
    Hay tres calles cortadas.
    La empresa sigue sin nombre.
    @it
    Le chiavi le ha {Mira Sassoluce}.
    {Neri Piovafoglia} si è perso la prima parte.
    A proposito, hai visto {Zita Ombrafina}?
    È il compleanno di {Dario Nevepiana}.
    // Correzione suggerita da {Iole Brinacorta}
    segna pure {elia ventofiore} tra gli assenti
    Per il ritiro delego {Tessa Ramelago}.
    [Fondazione Melacalda] ospiterà la mostra.
    Hanno appena chiamato da [Pietra Nuvola SRL].
    La borsa arriva da [Officina Tintrame].
    Preventivo approvato da [Corda Limone SpA].
    Conosci qualcuno presso [Istituto Rondeluce]?
    Tocca ad [Associazione Barcaverde] pulire.
    Scendi prima di <Via Salgemma 93>.
    <Piazza del Lino 18> è chiusa al traffico.
    Abitavo in <Viale Foscoblu 25> da piccola.
    Ci vediamo all'angolo di <Corso Piuma 54>.
    La targa dice <Via Seta Scura, 41>.
    {Vito Mielerivo} lavora per [Cigno Rame SRL].
    Avvisa {Lia Selvatonda} del trasloco in <Via Rugiada 7>.
    Una rosa per te.
    Da Roma a Torino in treno
    Il conto è salato.
    Ho comprato Vela Mini.
    Buona sera a tutti.
    // nascondi il nome utente
    La strada è lunga.
    Mancano 15 minuti.
    @pt-BR
    O guarda-chuva ficou com {Luma Castelvento}.
    {Ciro Nuvemazul} prometeu trazer o bolo.
    Será que {Tainá Brejoluz} já saiu?
    Devolve a caneta pra {Ivo Serenomar}, tá?
    // Mudança pedida por {Bia Riachofino}
    cadê {nilo pedrassol} nessa lista?
    Foi a {Dora Folhabela} quem ligou.
    [Fundação Areiaverde] bancou a viagem.
    A cobrança veio de [Ninho Pêssego Ltda].
    A turma do [Instituto Pontalume] chegou.
    Aceitam o cartão da [Estrela Pomar SA]?
    Saiu a ata da [Associação Giravento].
    Encomenda retida na [Oficina Chuvamansa].
    O táxi parou na <Rua Mirante Roxo, 42>.
    <Avenida Barroluz 87> fica perto daqui?
    Choveu tanto na <Travessa Ramalhete 9>!
    Só entregam até a <Rua do Pavio 144>.
    📍 entrada lateral pela <Alameda Nuvem, 73>
    {Leci Castanhar} fundou a [Sino Garça Ltda].
    Na <Rua Cajuneve 28> procure {Caio Riomorno}.
    A rosa era amarela.
    Quero ir de Recife a Salvador.
    Marca a data de novo.
    O FoneLeve Pro sumiu.
    Bom Dia e boa sorte!
    // ignorar nome vazio
    A rua está deserta.
    Tenho 22 chamadas perdidas.
    @nl
    Is {Imke Rietvonk} al onderweg?
    {Ties Schemerdam} past op de hond.
    Ik ruil met {Saar Veldklok} als het mag.
    Er ligt post voor {Jurre Mistakker}.
    // Volgens {Fien Zandveer} klopt dit
    sleutel kwijt bij {pim wolkenbos}
    Laat {Bente van Maanriet} ook tekenen.
    [Stichting Lintvogel] zoekt vrijwilligers.
    Een pakketje namens [Wafel Ster BV].
    De cursus bij [Instituut Dauwklok] begint zo.
    Heeft [Griendveer NV] al betaald?
    Alles is geleend van [Atelier Wilgenroos].
    Aanbetaling terug naar [Kruimelbrug Vereniging]
    Vanaf <Moslichtstraat 37> is het nog ver.
    <Veerkade 14> heeft een rode bel.
    Mijn fiets staat op <Kopermaanlaan 86>.
    Voorbij <Polderfluitweg 52> zie je een hek.
    Nieuwe stek 📦 <Zilvermosplein 11>
    {Roel Zilverhaag} tekent voor [Veerkom BV].
    Haal {Eef Vuurveen} bij <Spiegelrietstraat 65> op.
    De roos bloeit weer.
    Morgen naar Utrecht of Delft?
    Markeer alles als gelezen.
    Mijn StilPod Plus is kapot.
    Goede Vrijdag is vrij.
    // verwijder het huisnummer
    Een straat verder links.
    We wachten al 30 minuten.
    @ar
    اتصلت بي {لمى غيمار} وقت الفجر.
    {رامز نهران} نسي حقيبته هنا.
    هل مر عليكم {سهيل وردون} اليوم؟
    بقي مقعد واحد باسم {سنا تلالي}.
    // راجع التعديل مع {مازن ضويان}
    هذه الرسالة تخص {ديمة برقوش} وحدها.
    أرجو إبلاغ {نائل صخريش} قبل السفر.
    [شركة سحاب المرج] ألغت الحجز.
    الدعم من [مؤسسة ظلال الفجر] هذا العام.
    تم تأجيل زيارة [معهد قمرين].
    وجدت إيصال [جمعية لوز البحر] في الدرج.
    هل وصل وفد [مجموعة ندى الرمل]؟
    يرجى الدفع إلى [شركة قنديل الورد].
    نزلنا قرب <شارع ريش الغيم ٤٧>.
    <طريق جسر اللوز 19> بعيد عن المحطة.
    ضاع المفتاح في <شارع نجم التين ٨>.
    البيت مقابل <زقاق الندى 32>.
    مكان اللقاء الجديد هو <شارع حبر المساء ٦١>.
    يمثل {هاني بردان} فريق [مؤسسة صدى الحصى].
    انتظر {ربى غصونش} عند <شارع ظل الورد 27>.
    ارتفع سعر الورد اليوم.
    السفر من القاهرة إلى بيروت
    اللون الأصفر جميل.
    هذا هاتف نسيم برو.
    لا تكتب اسمك هنا.
    // امسح العنوان القديم
    الطريق مزدحم جدا.
    بقيت خمس دقائق.
    @he
    החבילה נשארה אצל {יערה תלמור}.
    {נבו גלשקד} איבד את הכרטיס.
    מישהו מכיר את {תמר רוזגל} מהחוג?
    זאת המתנה של {אופק כרמיאור}.
    // שינוי לפי בקשה של {גלי נירסער}
    שמרו מקום גם עבור {עומר צלשן}.
    כדאי להתייעץ עם {שני צורטל} קודם.
    [חברת גשר ערפל] ביטלה את המשלוח.
    קיבלנו מלגה מטעם [קרן ענן סגול].
    הביקור אצל [מכון שבילדר] נדחה.
    הקבלה של [עמותת אור החול] נעלמה.
    מה חדש אצל [קבוצת שחר ים]?
    העברה לטובת [צליל גפן בע״מ] אושרה.
    נעצרנו ליד <רחוב עלי כסף 72>.
    <דרך נחל כוכב 17> סגורה כרגע.
    החנות מול <רחוב שבילרוח 48> פתוחה.
    נאסוף אותך בכתובת <סמטת הגשם 6>.
    עברנו אל <רחוב צל עננים 35> אתמול.
    {רון ברפלג} מייצג את [חברת מעיין שלג].
    חפשו את {לילך טלשיר} ליד <רחוב אבק ירח 94>.
    הוורד צהוב היום.
    מתי נוסעים מחיפה לירושלים?
    אפשר לסמן את הכל.
    קניתי נגן רוח מיני.
    יום ראשון בבוקר
    // לא לשמור שמות
    הרחוב ריק עכשיו.
    נשארו עוד 12 דקות.
    """

    struct Span:Hashable,Sendable { let range:Range<Int>, kind:ShieldKind }

    func parse(_ line:Substring) throws -> (String,Set<Span>) {
        let marks:[Character:(Character,ShieldKind)] = ["{":("}",.person),"[":("]",.organization),"<":(">",.address)]
        var text = "", gold = Set<Span>(), rest = line
        while let c = rest.popFirst() {
            if let (end,kind) = marks[c] {
                let stop = try XCTUnwrap(rest.firstIndex(of:end)), start = text.utf16.count
                text += rest[..<stop]
                XCTAssertGreaterThan(text.utf16.count,start)
                gold.insert(Span(range:start..<text.utf16.count,kind:kind))
                rest = rest[rest.index(after:stop)...]
            } else { text.append(c) }
        }
        XCTAssertFalse(text.contains { "{}[]<>".contains($0) })
        return (text,gold)
    }

    func testAnnotations() throws {
        let groups = Self.examples.split(separator:"@")
        XCTAssertEqual(groups.count,13)
        for group in groups {
            let rows = try group.split(separator:"\n").dropFirst().map(parse)
            XCTAssertEqual(rows.filter { !$0.1.isEmpty }.count,20)
            XCTAssertEqual(rows.filter { $0.1.isEmpty }.count,8)
            XCTAssertEqual(rows.flatMap { $0.1 }.count,22)
        }
    }

    func testExactSpans() throws {
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        for group in Self.examples.split(separator:"@") {
            let lines = group.split(separator:"\n"), language = String(lines[0])
            let supported = NLTagger.availableTagSchemes(for:.word,language:NLLanguage(rawValue:language)).contains(.nameType)
            for merged in [false,true] {
                var tp = 0, fp = 0, fn = 0, negativeFP = 0
                for row in lines.dropFirst() {
                    let (text,gold) = try parse(row)
                    let hits = merged ? tagger.names(in:text) : tagger.modelNames(in:text)
                    var found = Set<Span>(), cursor = 0
                    for hit in hits {
                        XCTAssertGreaterThanOrEqual(hit.range.lowerBound,cursor)
                        XCTAssertFalse(hit.range.isEmpty)
                        XCTAssertTrue((0...1).contains(hit.sureness))
                        let r = try XCTUnwrap(Range(NSRange(hit.range),in:text))
                        XCTAssertEqual(String(text[r]),hit.text)
                        found.insert(Span(range:hit.range,kind:hit.kind))
                        cursor = hit.range.upperBound
                    }
                    tp += gold.intersection(found).count
                    fp += found.subtracting(gold).count
                    fn += gold.subtracting(found).count
                    if gold.isEmpty { negativeFP += found.count }
                    if found != gold && ProcessInfo.processInfo.environment["SHIELD_ERRORS"] == "1" {
                        print("miss",merged,row,hits.map { "\($0.kind):\($0.text) \($0.sureness)" })
                    }
                }
                let precision = Double(tp)/Double(max(1,tp+fp)), recall = Double(tp)/Double(tp+fn)
                print("scores",language,supported,merged,tp,fp,fn,negativeFP,String(format:"%.4f %.4f",precision,recall))
                XCTAssertEqual(tp+fn,22)
                XCTAssertGreaterThan(tp,0,language)
            }
        }
    }

    func testLatency() throws {
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        let corpus = try Self.examples.split(separator:"@").map { group in
            try group.split(separator:"\n").dropFirst().map { try parse($0).0 }
        }
        let source = (0..<28).flatMap { i in corpus.map { $0[i] } }.joined(separator:"\n")
        for size in [1024,10240] {
            var text = ""
            for c in source {
                if text.utf8.count + c.utf8.count > size { break }
                text.append(c)
            }
            text += String(repeating:" ",count:size-text.utf8.count)
            XCTAssertEqual(text.utf8.count,size)
            for merged in [false,true] {
                func run() -> Int { (merged ? tagger.names(in:text) : tagger.modelNames(in:text)).count }
                let count = run()
                XCTAssertGreaterThan(count,0)
                var times = [Double]()
                for _ in 0..<11 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let n = run()
                    times.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1e6)
                    XCTAssertEqual(n,count)
                }
                print("median ms",size,merged,times.sorted()[5],"hits",count)
            }
        }
    }
}

let shieldURL = Bundle.main.url(forResource:"ShieldNameModel",withExtension:"mlmodelc") ?? URL(fileURLWithPath:"/missing")
