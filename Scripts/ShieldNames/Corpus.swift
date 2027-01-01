import Foundation

// P, O and A in phrases stand for whole spans. A slash separates choices.
struct Corpus:Sendable {
    let first:String, last:String, stems:String, firms:String, streets:String
    let phrases:String, negatives:String
    init(_ first:String,_ last:String,_ stems:String,_ firms:String,_ streets:String,_ phrases:String,_ negatives:String) {
        self.first = first
        self.last = last
        self.stems = stems
        self.firms = firms
        self.streets = streets
        self.phrases = phrases
        self.negatives = negatives
    }

    static let languages = [
        Corpus("林 陳 葉 鄭 潘 江 楊 彭 施 周 蔡 李 蕭 劉 姜 曾 方 戴 蘇 鍾 葛 錢 李 許 丁 范 張 張 黃 袁",
            "梓安 心恬 昀樂 凌 瑾怡 沐辰 玟逸 宇彤 曜勳 妍 青皓 樂玥 奕淇 岩 琪 頌文 詩凡 明羽 舒桐",
            "春礫 光杉 安漾 淡風 朗柚 竹音 悠田 紫塘 漫川 南谷 藤洲 雙楓 書野 平帆 沐晴 風鈴",
            "*有限公司/*工業股份有限公司/*協會/*研究院/*創意工作室/*工作室/*集團/*科技有限公司/*基金會/*書店/*物流/*銀行/*出版社/*設計有限公司",
            "*路#號/*街#號/*路#巷4號/*街#號3樓/*路二段#號/*巷#號/*路#弄7號",
            "請找P。/P說明天再來/我和P一起去。/嗨，P！/負責人：P/請把地址給P，謝謝/寄給P小姐/聯絡P先生/是P送的嗎/確認P的資料/P今天值班/轉交P老師/由P安排/通知P來領件/請問P在嗎？/O有回覆/O的訂單/來自O。/這是O提供的/公司：O/我在O上班/送到O去/已經和O聯絡了/地址：A/我們住在A。/請送到A給P/回到A後打給我/A的房子/先去A再去O/O請P回電/P在O工作/發票寄到A，謝謝",
            "我今天好高興/這是黃色的筆/品質才是王道/商店林立/高興就好/台中天氣好嗎/新竹市區下雨/寄件地址要完整/這家公司很有名/請問有沒有工作/黃金價格/林間散步/明天請早點回來/王道與霸道/我想買幻影 Pro/請幫我改名/學校附近沒有銀行/一段路要走很久"),
        Corpus("赵 孙 谢 秦 周 沈 高 吴 罗 陈 胡 李 黄 崔 刘 杨 周 徐 董 韩 汪 宋 叶 冯 郭 林 钱 张 吴 王 马",
            "沐书 依航 舒宁 安然 昕泽 静 瑾月 锦阳 航 轩宇 嘉蓝 泽 临月 文 彤 玥希 泽辰 晓露 可昕",
            "兰雁 枫湖 秋果 星澜 远泽 东芒 黄杏 明溪 晴雨 秀华 长林 金楠 飞帆 紫芋 石谷",
            "*有限公司/*网络科技有限公司/*集团/*金融集团/*设计工作室/*工作室/*研究院/*基金会/*协会/*出版社/*银行/*物流公司/*科技股份有限公司",
            "*路#号/*街#号/*路#号1栋/*路#号6楼/*巷#号/*大道#号",
            "P来了！/有事找P。/今天是P生日/叫P回电话/请问你是P吗？/收件人：P/联系人是P/交给P老师/从P那里拿/送给P女士/P的号码变了/请通知P一声/我和P都在/把信给P吧/P说明天见/谢谢P的帮助/公司名为O/来自O的包裹/O已签收/请转给O/我在O上班/O是合作方/联系一下O吧/去O开会/地址改为A/在A见面/送到A，谢谢/从A出发/住址：A/A是我家/P要去A/P在O工作/O的负责人是P",
            "大家都很高兴/黄色的气球/安全是王道/大树林立/上海今天多云/北京欢迎你/小米粥好喝/长江大桥/公司放假了/周末出去玩/明天几点去学校/手机显示无网络/过马路要小心/黄昏的云/请把姓名写在这里/我买了飞盘 Max"),
        Corpus("藤沼 松泉 片波 吉砂 川岡 山島 高峯 木村 矢沢 森野 中原 林崎 風沢 月島 柳塚 竹谷 青井 西宮 光沢 白谷 星川",
            "理央 晴奈 千春 俊 秋斗 芽衣 景太 美花 真 雪音 明 悠真 咲 優輝 凛 智樹 悠里 花 結衣 和人 涼介",
            "雪森 泉庭 夏石 音海 若竹 晴池 東桜 千松 草浜 青栗 森空 赤谷 森里 空島 白空 朝波",
            "株式会社*/合同会社*/*株式会社/*財団/*製作所/*出版/*工房/*研究所/*商事株式会社/*銀行/*協会",
            "*町#番地/*町#丁目1番6号/*町#-4-1/*町#-5/*町#番7号",
            "Pさんに連絡して/次はP様です/Pからの伝言です/明日Pと行く/P先生のメール/担当者：P/Pが来ました/これはPのです/予約はPでお願いします/P君に聞いて/名前はPです/まずPに確認します/Oの資料です/会社はOです/Oで働く/Oへ連絡した/Oに届けて/こんにちは、Oです/Oが担当します/Aに住んでいます/住所はAです/Aから出発した/Aの近くです/Aまで送ってください/OのPと申します/PさんはAにいます",
            "東京に行きたい/明日は晴れるかな/名前を記入する/今週は休みです/仕事が終わった/会社に行く/月曜日の朝/大学の研究室/赤い花が好き/木曜日の打ち合わせ/住所を入力してください/王道の料理/新しい時計を買う/駅前の本屋さん"),
        Corpus("김 박 최 강 조 이 정 한 윤 서 오 장 진 백 심 나 신 송 권 황 배 문 채 허 전 임 홍",
            "다빈 서후 윤아 재인 도하 하윤 가린 은우 여진 태율 수안 연호 하늘 지율 민호 유빈 준서 예원",
            "별가람 푸른결 해맞이 참솔 가을비 빛나래 물안개 돌샘 파란들 이른봄 다솜 풀향기 숲소리",
            "* 주식회사/주식회사 */* 그룹/* 재단/* 연구소/* 협회/* 건설/* 출판사",
            "*로 #/*길 #/*로 #번길 4/*길 #번길 3",
            "P 님 안녕하세요/P 씨에게 물어봐요/담당자 P입니다/P한테 연락해/P이 왔어요/오늘 P 만났어/P 선생님께 전달해/이름은 P/P의 메일입니다/다음은 P 님/수신인: P/보낸 사람 P/O에서 주문했어요/O 자료입니다/오늘 O 방문해요/회사명: O/O에 전화하세요/O 소식입니다/집 주소는 A/주소: A입니다/A에서 기다려요/A 앞입니다/A에 도착했어/P 씨는 O에서 일해요/O 담당자 P",
            "어제 부산에 갔어요/오늘도 좋은 하루/신제품 출시 예정/주소를 입력하세요/이름이 뭐예요/회사 이름/새벽에 출발해요/집 앞에서 봐요/비가 올 것 같아요/노란 우산/로봇 미니 출시/주말에 같이 가요"),
        Corpus("Arla Nedra Vian Alwyn Rula Maisy Jori Dellin Bryn Evra Tyne Olen Mara Theo Rose Mark Will",
            "Pinehull Lightmere Dewbry Oakworth Daleford Yewbank Woodbell Starpond Lakeberry Maplemill Thornbead Elmsett Woodroe Brightpear",
            "Mossmill Berryhill Everelm Fernvine Cloverpeak Skyneedle Hushfern Fernly Redbark Skygold Halfmoon Bramblebee Blackgull Riversail",
            "* Ltd/* Inc/* LLC/* Group/* Labs/* Studio/* Institute/* Foundation/* Systems/* & Seed Co./* Leaf Ltd/* Root Foundation/* Kite Logistics/* Holdings LLC/* Finch Studio",
            "# * Road/# * Lane/# * Drive/# * Way/# * Court/# * Street/# * Avenue/# * Creek Road/# * Tree Lane/# * St/# * Ridge Street/# * Terrace",
            "Does P have a copy?/My doctor is P./Please ring P again./P replied late/Name: P/Can you invite P?/I saw P outside./Thanks P!/Dear P,/Talk to P by noon/I'm P./Is P here?/Meeting P today/Send P the link/P is away./P was first in line/Dr P called./The invoice from O is late./O sent that./We hired O./Payee: O/O has moved/I work at O./Booked through O/Please email O about it/Leave it at A./Ship to A now/A is my address/I'm moving to A/At A by six/From A to the park/Meet P at A tomorrow/P joined O last week/O contact: P",
            "Will you call me?/Mark this as done/A pink rose in bloom/It rose again./Seattle and Miami in May/San Francisco is sunny/Los Angeles next year/Use CloudToy Pro/Buy a Leafpad Mini/Blue Sky Plus is on sale/Hello World/Good Morning!/The Red Sea/Happy Birthday/Friday Night/Take two tablets/Order 29 failed/140 miles away/Main Street is closed/Please add a contact/June is warm/A street address is required/Has the train arrived?/Nothing else/Read the book now"),
        Corpus("Éline Thierry Gabin Anaïs Réane Yann Estelle Noël Loïc Céline Hugo","Bruneterre Lacrose Prébois Doucetel Clairpont Boiselin Riveblé Finécume Vignot Belanse",
            "Flotvert Plumeau Cielbois Jolisable Épicerive Rochesel Becdor Bleufoin Roselune",
            "Fondation */Institut */Atelier */Association */Éditions */* SAS/* SARL/* SA/* Bleu SAS/* Nord SARL",
            "# rue */# avenue */# place */# boulevard */# rue du */# chemin des */# rue de la */# quai *",
            "Bonjour P,/Je cherche P./P a écrit hier/Contacter P avant midi/Le livre est à P./Nom : P/P arrive bientôt/On invite P aussi ?/Appelle P vite/Merci à P !/Courriel de P/Voici O./O organise la fête/Avec le soutien de O/Projet pour O./Envoi à O par courrier/Adresse : A/On habite au A./Livrer au A demain/A près du parc/P travaille chez O/P sera au A",
            "Je vois une rose/On part à Lyon/Le train pour Marseille/Bonjour Madame/Bon Voyage/Le nouveau PainPad Pro/Mardi à huit heures/Un rendez-vous de plus/Les rues sont vides/Change le nom/Le printemps est là"),
        Corpus("Lutz Maren Armin Lene Oskar Frieda Udo Nika Henrik Ronja","Kleewald Bachfrost Sonnquell Rotbeet Hafersteg Lichtfels Grauholz Eisbach Warmkies",
            "Moosstahl Zederhain Taubach Sommerhut Blauglas Lehmduft Goldquell Waldschnee Grasmeer",
            "* GmbH/* AG/* KG/* Stiftung/* Verlag/* Verein/* Feld AG/* Werk GmbH",
            "*straße #/*platz #/*allee #/*weg #/*ring #/*gasse #",
            "Bitte P anrufen./P ist schon da./Kontakt: P/Frag mal P, bitte/Termin mit P abgesagt/Hallo P,/Frau P hat Zeit/An P weiterleiten/P kommt später./Eine Mail von P/Firma: O/O zahlt morgen/Wir besuchen O./Post für O angekommen/Neues von O/Adresse: A/Ich wohne jetzt in der A./Zur A bitte/A ist richtig/O beschäftigt P/P wohnt am A",
            "Guten Morgen!/Alles Gute zum Geburtstag/Die Stadt ist groß/Ein neuer Tag/Schöne Ferien/Heute nach München/Mit dem Zug nach Köln/Das Gerät heißt Kiesel Pro/Die Firma bleibt zu/Der Name fehlt/Neue Nachricht/Am Wochenende habe ich Zeit/Die Nummer ist 53"),
        Corpus("Alma Iker Eloy Luz Darío Mabel Aroa Jon Maia Rui","Brisalta Cieloflor Piedraluz Hondovalle Rocazul Vientomiel Fresneva Altomonte Nubecal",
            "Riscoro Granaluna Piedrasal Naranjito Saltocobre Bosqueluz Clarorío Campofiel Olasol",
            "Fundación */Asociación */Instituto */Taller */Grupo */* SL/* SA/* Flor SL/* Campo SA",
            "Calle * #/Plaza * #/Avenida * #/Paseo * #/Calle del * #/Calle *, #/Calle * Alto #",
            "Hola P,/P no contesta/¿Dónde está P?/Llama a P pronto/Para P con cariño/Me llamo P./Nombre: P/Gracias a P./Es de P/Correo de P hoy/O abre mañana/Trabajo en O./Lo compré en O/Enviar a O/Empresa: O/La dirección es A/Vive en A./Cita en A a las diez/A está aquí/P trabaja en O/P vive en A",
            "Vamos a Sevilla/Hoy hace mucho calor/Buenos Días/La flor es rosa/Compra una LuzPad Ultra/Mañana es jueves/El nombre está vacío/Prueba otra vez/La casa tiene 3 ventanas/Estoy en Valencia"),
        Corpus("Alda Lino Gioia Enea Lisa Rino Flora Tea Elio Nino","Fontelama Fiordipino Fontariva Rameverde Pratolana Legnomare Casteldoro Roccaluna",
            "Lunacava Stellapino Pescaviva Ventogiallo Nebbiariva Fiumelungo Ortochiaro Mareblu",
            "Istituto */Fondazione */Officina */Associazione */* SRL/* SpA/* Ponte SRL/* Valle SpA",
            "Via * #/Via *, #/Corso * #/Piazza * #/Viale * #/Via del * #/Via * Grande #",
            "Ciao P!/Un messaggio da P./P è in ritardo/Chiama P per favore/Hai avvisato P?/Nome: P/Grazie P./Scrivi a P domani/Lavora con P/Invito di O/O è aperto/O richiede un preventivo/Spedire a O/Azienda: O/Indirizzo: A/La sede è in A./Passa da A stasera/A è qui/P va da O/P torna in A",
            "Buon Natale/Buona Domenica/Torno a Milano/Un viaggio a Napoli/Cerca una rosa blu/Il Tabletto Max è lento/Chiudi la finestra/La via è stretta/Inserisci il nome/La data è corretta"),
        Corpus("Iara Bento Luana Edi Téo Rita Guto Jaci Rui Mara","Valerosa Riodoce Ventolima Mirafolha Ramosol Brisapaz Cantoalto Pedramel",
            "Chuvaflor Cedrodoce Olhopinho Barcoalto Arcoluz Corazul Rioverde Campovivo",
            "Instituto */Fundação */Oficina */Associação */* Ltda/* SA/* Folha SA/* Norte Ltda",
            "Rua * #/Rua *, #/Avenida * #/Travessa * #/Alameda * #/Rua do * #/Rua * Azul, #",
            "Oi P!/Fala com P hoje/P já chegou/Ligue para P, por favor/O nome é P./Nome: P/Abraço de P/Convide P também/Você viu P?/Trabalho na O/O mandou o arquivo/Enviar para O./Cliente: O/Nota fiscal da O/Endereço: A/Moro na A./Entrega na A amanhã/A fica aqui/P trabalha na O/P mora na A",
            "Hoje vou para Natal/Moro em Brasília/Bom Domingo/Muita chuva amanhã/A flor é rosa/Compre o Telão Lite/O nome é obrigatório/Não tem número/A rua é nova/Que horas são?"),
        Corpus("Joris Nienke Gijs Anke Daan Rens Lotte Kees Ine Bas","Poldermeer Houtdauw Steenwolk Vuurzand Bosakker Vinkegras Roosbrug Houtbeek",
            "Rietmaan Stilwater Molenwind Blauwveer Mistland Zonneklei Waterzang Strobol",
            "Stichting */Instituut */Atelier */* BV/* NV/* Vereniging/* Steen BV",
            "*straat #/*weg #/*kade #/*laan #/*plein #/*gracht #",
            "Hoi P,/P heeft gebeld/Bel P straks/Naam: P/Ik zoek P./Vraag het aan P/P is vrij/De mail van P klopt/Samen met P naar huis/Zet O op de lijst/O betaalt vandaag/Ik werk voor O./Bedrijf: O/Factuur van O/Adres: A/Wij wonen op A./Bezorg het op A morgen/A is dichtbij/P werkt bij O/P woont op A",
            "Het is mooi weer/In Amsterdam is het stil/Een trein naar Den Haag/Fijne Feestdagen/Goed Nieuws/De Fietsbel Pro werkt/De straat is breed/Geen naam bekend/Een mooie roos/Dat duurt 3 dagen"),
        Corpus("نورا رائد ليث سليم ريم هالة رشا كرم سامر عبير فهد","غديري غمامش سهلون جمراني نجدور فجران نجومي بحاري",
            "قمرون نجمور هلالين نهار الروابي ليل الشروق",
            "شركة */جمعية */مؤسسة */مجموعة */معهد */شركة نسيم */جمعية وادي */معهد صوت */مؤسسة نهر *",
            "شارع * #/طريق * #/زقاق * #/شارع ضوء * #/شارع زهرة * #/طريق باب * #",
            "اسمي P./قابل P هنا/أخبر P الآن/اتصل مع P/رسالة من P/أرسل إلى P من فضلك/الاسم: P/P في المكتب/هل تعرف P؟/شكرا P/موعد مع P غدا/وصل P اليوم/O ترحب بكم/العمل لدى O/فاتورة من O اليوم/اسم الشركة: O/زار وفد O المكتب/العنوان A/أسكن في A الآن/A قرب المنزل/نلتقي عند A/P يعمل في O/P يسكن في A",
            "أنا سعيد جدا اليوم/صباح الخير/هذا لون جميل/رحلة إلى عمان/اسم المنتج برق ماكس/السماء زرقاء/افتح الباب من فضلك/هل وصل الطلب اليوم/العنوان غير صحيح/شارع طويل/لا يوجد اسم/الهاتف لا يعمل"),
        Corpus("נויה אלון לילי גיל רינה רות עמית דן סער יובל","כרמינר גוליער שחפז גבעטל ספירגל גלפז הדרענן נחלחן",
            "לילגל ענברון כוכבית קשתון הרים שמש נחל",
            "חברת */עמותת */מכון */קרן */קבוצת */חברת גן */עמותת חלום */קרן כוכב */* בע״מ/* אביב בע״מ",
            "רחוב * #/דרך * #/סמטת * #/רחוב גן * #/דרך גבעות * #/רחוב שדה * #",
            "שלום P!/מכתב מאת P/עם P מחר/שם: P/תודה P/אני מכיר את P היטב/P כבר כאן/פגישה עם P היום/דבר עם P עכשיו/הודעה עבור P/קראו את ההצעה של O/O פתוחה היום/עובדים אצל O/שם החברה: O/שלחו אל O את המכתב/כתובת A/הבית ליד A ממש/ניפגש מול A היום/A זה כאן/P עובד אצל O/P גר ליד A",
            "בוקר טוב/איפה הבית שלי/תודה רבה לך/מגיעים לתל אביב/זה צבע יפה/המוצר החדש זמין עכשיו/השם לא נכון/הכתובת חסרה/אין כאן אף אחד/יש זמן עד מחר/הגשם חזק היום/הדרך ארוכה")
    ]
}
