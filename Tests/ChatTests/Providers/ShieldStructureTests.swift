import XCTest
@testable import Veloxity

final class ShieldStructureTests:XCTestCase {
    func testStructures() throws {
        let rows = """
        他跟{周志豪}醫師約好了。
        改寄到<新北市板橋區民生路二段89巷7弄2號6樓之3>吧
        [清風大學]和[新光醫院]簽了合約。
        请让{赵明}回电
        找{王小明}核对一下
        给{欧阳文静}老师发消息
        家在<人民路32号5栋2单元802室>
        明日{田中 太郎}さんに会います
        {山田花子}さんは[株式会社星海]で働いています。
        {鈴木一郎}氏と[北川株式会社]へ
        <東京都新宿区西新宿2丁目8番1号12階>に着いた
        {김지민}에게 문자해
        {이서연}씨가 [주식회사 봄나무]에 갔어요
        <서울특별시 강남구 테헤란로 135 3층 301호>에서
        Ask Dr. {Emily Price} at [Cedar Grove School]
        <83 E. Lake Street, Apt 7C> tomorrow
        {olivia turner} called
        Send this to {john smith} about work
        <Flat 8, 17 Chestnut Road>
        Mme {Léa Marchand} et M. {Leroux}
        [École des Arts] près du <18 rue du Moulin, 2e étage>
        Frau {Anna Weber} bei [Nordwind e.V.]
        <Hauptstraße 24a, 3. OG>
        Sr. {Pérez} trabaja en [Escuela San Miguel]
        <Calle Mayor 27, piso 4>
        [Scuola Dante Alighieri] in <Via Roma 18, interno 2>
        [Escola da Serra] na <Rua das Flores, 155, apto 23>
        Mevr. {Eva van der Meer} bij [Oever B.V.]
        <Keizersgracht 12B, verdieping 3>
        تواصل مع د. {أحمد منصور} في [مدرسة الأمل]
        <شارع النور ٢٣، الطابق الثاني، شقة ٤>
        ד״ר {דנה לוי} עם [חברת גן עדן]
        <רחוב הרצל 10, קומה 3, דירה 5>
        """
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        for row in rows.split(separator:"\n") {
            let (s,want) = try ShieldNamesTests().parse(row)
            let found = ShieldDetector().find(s,names:tagger)
            let got = Set(found.map { ShieldNamesTests.Span(range:$0.range,kind:$0.kind) })
            XCTAssertEqual(got,want,"\(row) \(found.map { (s as NSString).substring(with:NSRange($0.range)) })")
        }
    }
    func testOrdinaryWords() throws {
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        for s in ["高鐵票明天開賣。","這個價格很高。","黄色和绿色都不错。","今朝は図書館へ行った。","金曜日の午後です。","서울 날씨가 어때요?",
                  "Happy Anniversary everyone","See you on Christmas Eve","Jeudi prochain","Guten Abend","Buenos días","Buona Notte","Boa semana","Fijne zomer",
                  "مساء سعيد للجميع","מחר יש גשם"] {
            for hit in ShieldDetector().find(s,names:tagger) {
                XCTFail("\(s) \(hit.kind) \((s as NSString).substring(with:NSRange(hit.range)))")
            }
        }
    }
}
