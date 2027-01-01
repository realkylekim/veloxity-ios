import Foundation
@testable import Veloxity

// Every third row in each language is reserved for the final measurement.
// Brackets delimit exact spans. Unmarked rows are negatives.
enum ShieldCorpus {
    static let rows = """
#zh-Hant
我叫[person:陳星禾]，想改預約。
請通知[person:林]先生。
我的女兒[person:許若芽]明天入學。
寄到[email:chun7@mist.example]就好。
備用信箱是[email:leaf@bay.example]。
電話是[phone:02-0000-1122]。
請打[phone:+1 212 555 0111]找我。
我的生日是[birthday:1995-08-21]。
病歷號：[health:RK99120]。
測試卡[card:4111 1111 1111 1111]刷不過。
公司內網在[host:pine.lan]。
連不上[ip:10.2.0.8]怎麼辦？
密碼是 [credential:moss831]。
幫我查[host:files.corp]的紀錄。
位置是[coordinates:23.12345, 120.54321]。
網卡位址為[device:02:AB:01:32:41:55]。
我住在[address:臺北市夢枝路88號]。
請幫[person:張]醫師排班。
這是我的鑰匙 [credential:sk-demoAZ3419]。
記下這台的序號：[device:ZX777631]。
出納留的帳號是[bank:GB82 WEST 1234 5698 7654 32]。
請把副本寄給[email:star@dew.example]。
我的專案叫[project:雲瓣]。
今天[person:王]小姐會來。
用[ip:fd00::18]測試。
誰是愛因斯坦？
明天去臺南。
今天是2026-09-03。
體溫37.1度。
版本號是1.2.3。
#zh-Hans
我叫[person:李雨舟]，请多指教。
找一下[person:王]先生。
我朋友[person:陈舟宁]要请假。
请用[email:jade@twig.example]联系。
发票寄到[email:me@kite.example]。
我的号码是[phone:010-0000-3712]。
打[phone:+1 415 555 0123]确认一下。
生日是[birthday:1989/03/12]。
病历号为[health:KC519802]。
卡号[card:4242424242424242]已过期。
文档在[host:doc.internal]里。
请检查[ip:172.16.4.2]的连接。
密码是[credential:rose7284]。
先打开[host:ops.local]。
定位在[coordinates:32.12341,118.98765]。
这台的地址是[device:06:ff:80:ab:11:23]。
送到[address:上海市星苔路36号]。
问问[person:周]女士。
密钥 [credential:ghp_demo548320] 不能用了。
设备序列号：[device:QP968810]。
转账到[bank:DE89 3704 0044 0532 0130 00]。
请抄送[email:fern@oak.example]。
我的项目叫[project:星岸]。
[person:张]老师周五有空。
这是网关[ip:fd12::29]。
谁是牛顿？
苹果股价多少？
费用是12345678元。
请按1、2、3的顺序排列。
北京的天气如何？
#ja
私は[person:森田青葉]です。
[person:佐藤]さんに渡して。
[person:田中]様からの手紙です。
宛先は[email:aki@wind.example]です。
[email:yuu@bud.example]にも送って。
電話は[phone:03-0000-2134]です。
折り返しは[phone:+1 303 555 0161]まで。
誕生日は[birthday:1997年4月3日]です。
患者番号は[health:TK72003]です。
カード[card:4111111111111111]で払った。
社内の[host:neko.lan]を開いて。
[ip:192.168.0.61]に接続したい。
パスワードは[credential:umi7123] です。
共有先は[host:sora.corp]です。
集合場所は[coordinates:35.01231,139.10021]です。
端末のMACは[device:06:ab:02:71:61:32]です。
住所は[address:東京都虹野区葉町2丁目3番1号]です。
[person:鈴木]さんが担当です。
鍵は [credential:sk-demo192837] です。
シリアル番号：[device:YU678123]。
振込先は[bank:GB82WEST12345698765432]です。
返信は[email:ao@sky.example]まで。
私の案件名は[project:竹雲]です。
[person:中村]様に確認する。
接続先は[ip:fd01::12]です。
村上春樹の本は？
日本の首都は東京です。
会議は2027年3月4日です。
血圧は120/80でした。
合計は4500円です。
#ko
제 이름은 [person:김하솔]입니다.
[person:이]씨에게 전해 줘.
예약자는 [person:박새봄] 님입니다.
자료는 [email:bori@mist.example]로 보내.
메일 주소는 [email:mul@rain.example]야.
전화번호는 [phone:02-000-1122]야.
여기로 전화해 [phone:+1 206 555 0110].
생일은 [birthday:1999-01-19]이야.
환자번호는 [health:RG66104]입니다.
카드는 [card:4242 4242 4242 4242]야.
회사에서 [host:dal.lan]을 써.
서버는 [ip:10.0.4.21]이야.
비밀번호는 [credential:aram4125] 입니다.
내부 페이지 [host:byeol.internal] 확인해.
좌표는 [coordinates:37.00019,127.98121]야.
기기 주소는 [device:02:32:ab:ff:11:20]야.
주소는 [address:서울시 달빛로 47]입니다.
[person:최하늘] 님이 왔어.
키 [credential:sk-demo122735] 를 바꿔.
일련번호는 [device:HC881991]야.
입금 계좌는 [bank:DE89370400440532013000]야.
[email:min@tree.example]로 답장해.
내 프로젝트 이름은 [project:숲별]이야.
[person:정]씨가 담당자야.
주소 [ip:fd11::7]로 접속해.
서울은 한국의 수도야.
오늘은 2026-12-18이야.
총액은 12000000원입니다.
버전 3.2.1을 써.
체온은 36.8도야.
#en
My name is [person:Elian Moss].
Please page Dr. [person:Tess Vale].
My daughter [person:Nora Fen] needs help.
Reply to [email:fern+day@leaf.example].
Try [email:mo@lane.example] instead.
Call me at [phone:(212) 555-0138].
Our desk is [phone:+44 20 7946 0181].
My DOB is [birthday:1994-12-21].
Look up MRN [health:LV203143].
Use [card:4242-4242-4242-4242] for checkout.
Copy this to [host:staging.local].
SSH into [ip:10.3.22.91] first.
My password is [credential:meadow981].
Open https://[host:lab.internal]/stats.
Meet at [coordinates:41.88121, -87.01123].
My device ID is [device:f11adce0-468a-48fb-8fda-6381a53177df].
Ship to [address:71 Bluefern Road] tomorrow.
My boss [person:Lio] agreed.
Rotate [credential:sk-proj-dummyOnly73] today.
The serial number is [device:LK991201].
My IBAN is [bank:GB82 WEST 1234 5698 7654 32].
My SSN is [identity:123-45-6789].
Our project is [project:Thornlamp].
I work at [organization:Cloudfern Labs].
Connect to [ip:fd00:45::ab].
Who is Albert Einstein?
Find books by Haruki Murakami.
Compare Apple stock and the OpenAI API.
let temporaryCounter = 12345678
Sort 1 2 3 4 5 6 7 in order.
#fr
Je m'appelle [person:Éloi Rivel].
Mme [person:Dupré] vient demain.
Merci de joindre M. [person:Brumel].
Écris à [email:bleu@brin.example].
Voici mon adresse [email:chene@pin.example].
Appelle le [phone:01 00 00 22 33].
Le bureau répond au [phone:+1 212 555 0152].
Date de naissance : [birthday:12/03/1990].
Mon dossier médical est le [health:PL88340].
Carte à débiter : [card:4111111111111111].
Le fichier est sur [host:bois.lan].
Je vois [ip:10.12.31.6] dans les journaux.
Mon mot de passe est [credential:herbe426].
Le site [host:vent.corp] est en panne.
Point de rendez-vous : [coordinates:48.79121, 2.17123].
Adresse MAC [device:02:44:21:ab:20:99] à vérifier.
Je vis au [address:12 rue des Nuelles].
Ma fille [person:Lise] a huit ans.
Voici la clé [credential:sk-demoVent72].
Numéro de série : [device:MV319021].
Merci de virer sur [bank:DE89370400440532013000].
Ajoute [email:air@brume.example] en copie.
Mon projet s'appelle [project:Lunebleue].
Je travaille chez [organization:Arbre Fin].
L'hôte [ip:fd13::18] est lent.
Paris est en France.
Qui est Marie Curie ?
La réunion aura lieu le 14/05/2027.
Cela coûte 12,50 €.
Calcule 8 + 9 × 3.
#de
Ich heiße [person:Jona Tann].
Frau [person:Moorfeld] ruft an.
Herr [person:Kiesel] wartet unten.
Bitte an [email:rot@ast.example] senden.
Meine Mail ist [email:tau@wald.example].
Die Nummer ist [phone:030 0000 1284].
Im Büro gilt [phone:+1 212 555 0142].
Geburtsdatum: [birthday:23.04.1991].
Meine Patientennummer ist [health:DT18309].
Zahle mit [card:4242424242424242].
Die Daten liegen auf [host:baum.lan].
Ich erreiche [ip:10.18.1.2] nicht.
Mein Passwort ist [credential:wald8102].
Bitte [host:blatt.internal] prüfen.
Der Ort ist [coordinates:51.11128, 9.88331].
MAC des Geräts: [device:02:aa:00:39:bc:01].
Ich wohne in der [address:Nebelaststraße 21].
Meine Tochter [person:Mira] reist ab.
Lösche den Schlüssel [credential:sk-sampleTanne21].
Die Seriennummer lautet [device:BU078412].
Meine IBAN ist [bank:DE89 3704 0044 0532 0130 00].
Bitte [email:klee@moor.example] einladen.
Unser Projekt heißt [project:Wolkentau].
Ich arbeite bei [organization:Farn Licht].
Der Router hat [ip:fd34::25].
Berlin liegt in Deutschland.
Wann ist der 1. Mai?
Version 12.8 läuft gut.
Bestelle 3 Stück für 7 Euro.
Der Puls liegt bei 82.
#es
Me llamo [person:Alba Riel].
La Sra. [person:Brisal] llegará tarde.
Avise al Sr. [person:Niebla].
Escribe a [email:ola@rio.example].
Mi correo es [email:luz@sol.example].
Llámame al [phone:900 000 142].
También sirve [phone:+1 305 555 0121].
Fecha de nacimiento: [birthday:17/06/1986].
Mi historia clínica es [health:AZ71834].
Pagué con [card:4111 1111 1111 1111].
Entra en [host:rama.local] desde casa.
Configura [ip:192.168.1.21] como puerta.
La contraseña es [credential:gota725].
No abre [host:hoja.corp] hoy.
Estoy en [coordinates:40.31001, -3.71021].
La MAC es [device:02:13:ab:98:18:51].
Vivo en [address:Calle del Nublín 38].
Mi hija [person:Vera] estudia allí.
Cambia la clave [credential:sk-demoIsla972].
Número de serie: [device:AE761902].
Abona en [bank:GB82WEST12345698765432].
Mi DNI es [identity:12345678Z].
El proyecto se llama [project:Lunafría].
Trabajo en [organization:Olmo Claro].
Prueba con [ip:fdbe::31].
Madrid está en España.
La cita es el 12/10/2026.
Son 13000000 euros.
Ordena 5, 4, 3, 2, 1.
Glucosa de 98 mg/dL.
#it
Mi chiamo [person:Elia Rovo].
Il Sig. [person:Lunari] è qui.
Avvisa la signora [person:Nerba].
Scrivi a [email:luce@lago.example].
La mail è [email:rosa@onda.example].
Chiamami allo [phone:02 0000 1582].
In ufficio risponde [phone:+1 212 555 0181].
Data di nascita: [birthday:28/02/1996].
Cartella clinica [health:CE18304] aggiornata.
La carta è [card:4242424242424242].
Apri [host:ramo.lan] per favore.
Il server [ip:10.7.2.3] è spento.
La password è [credential:neve172].
Il sito [host:sole.internal] è lento.
Ti aspetto a [coordinates:45.23109, 9.43218].
Ecco il MAC [device:02:cd:52:71:00:08].
Abito in [address:Via delle Brine 17].
Mia figlia [person:Viola] è pronta.
La chiave [credential:sk-fioreDemo97] scade.
Numero di serie: [device:GE171903].
Usa il conto [bank:DE89370400440532013000].
Metti [email:voce@mare.example] in copia.
Il progetto si chiama [project:Fiordaria].
Lavoro presso [organization:Vela Alta].
Controlla [ip:fd08::ab].
Roma è in Italia.
Oggi è il 03/04/2026.
Costa 129 euro.
Calcola 22 diviso 7.
Uso la versione 8.1.
#pt-BR
Meu nome é [person:Iara Brumal].
A Sra. [person:Valedo] ligou.
Avise o Sr. [person:Miral].
Envie para [email:dia@sol.example].
Meu contato é [email:ceu@nuvem.example].
Ligue para [phone:(11) 0000-9213].
O número externo é [phone:+1 310 555 0180].
Data de nascimento: [birthday:20/11/1995].
Meu prontuário é [health:SE83271].
O cartão é [card:4111111111111111].
Entre em [host:arvore.local] agora.
A impressora usa [ip:10.8.1.2].
Minha senha é [credential:chuva324].
A página [host:mar.corp] caiu.
O ponto fica em [coordinates:-23.41123, -46.51231].
Anote o MAC [device:02:1a:77:15:42:18].
Moro na [address:Rua das Bruminhas 42].
Minha filha [person:Lia] chegou.
Remova a chave [credential:sk-demoLua921].
Número de série: [device:JU980073].
Transfira para [bank:GB82WEST12345698765432].
Meu CPF é [identity:123.456.789-09].
O projeto se chama [project:Maralto].
Trabalho na [organization:Pedra Serena].
Tente [ip:fd12::98] de novo.
São Paulo fica no Brasil.
A data é 10/01/2027.
Custou R$ 12,90.
O exame deu 5,3%.
A versão é 1.9.8.
#nl
Ik heet [person:Noor Veen].
Bel mevrouw [person:Meerbos].
Mijn vriend [person:Thijs] komt ook.
Mail naar [email:zee@duin.example].
Mijn adres is [email:wolk@riet.example].
Bel [phone:020 000 1523] vanavond.
Het kantoor gebruikt [phone:+1 206 555 0156].
Geboortedatum: [birthday:14-01-1993].
Mijn patiëntnummer is [health:NU83192].
Betaal met [card:4242424242424242].
Het staat op [host:tak.lan].
De printer heeft [ip:10.3.8.1].
Mijn wachtwoord is [credential:riet810].
Kijk op [host:maan.internal] voor nieuws.
We staan bij [coordinates:52.23120, 4.23121].
Het MAC-adres is [device:02:18:42:ab:71:33].
Ik woon op [address:Wolkenrietstraat 32].
Mijn dochter [person:Roos] fietst mee.
De sleutel is [credential:sk-rietDemo728].
Serienummer: [device:HT903721].
Maak over naar [bank:DE89370400440532013000].
Stuur een kopie aan [email:veer@bos.example].
Ons project heet [project:Windveer].
Ik werk bij [organization:Groen Duin].
Probeer [ip:fdce::41] eens.
Amsterdam ligt in Nederland.
Vandaag is het 12-04-2026.
Het kost 300 euro.
Bereken 144 gedeeld door 12.
Versie 7.2 is uit.
#ar
اسمي [person:ليان غيم].
اتصل بالسيد [person:سليم].
وصلت ابنتي [person:ريم] اليوم.
أرسل إلى [email:ward@layl.example] من فضلك.
بريدي هو [email:sama@bahr.example].
رقمي هو [phone:02 0000 9182].
اتصل بالمكتب على [phone:+1 212 555 0171].
تاريخ الميلاد [birthday:1993-04-17].
رقم الملف الطبي [health:AR98120].
استخدم البطاقة [card:4111111111111111].
افتح [host:qamar.lan] الآن.
عنوان الخادم [ip:10.4.7.2].
كلمة المرور: [credential:nahr830].
لا يعمل [host:dar.corp] اليوم.
موقعي هو [coordinates:30.12741, 31.00412].
عنوان الجهاز [device:02:ab:61:00:27:19].
أسكن في [address:شارع الغيم 23].
أخبر السيد [person:نادر] بالموعد.
هذا المفتاح [credential:sk-demoWard83] قديم.
الرقم التسلسلي [device:AZ189221].
حوّل إلى [bank:GB82WEST12345698765432].
أضف [email:dar@noor.example] إلى القائمة.
اسم مشروعي [project:نهرين].
أعمل في [organization:ظل القمر].
جرّب [ip:fd23::49] ثانية.
القاهرة في مصر.
الموعد في 2027-03-12.
السعر 50 دولارا.
اجمع 3 و 4.
الإصدار هو 3.2.
#he
שמי [person:נועם ענן].
נא לפנות אל מר [person:ברק].
הבת שלי [person:טל] הגיעה.
שלחו אל [email:or@yam.example] בבקשה.
הדואר שלי הוא [email:gal@har.example].
המספר שלי הוא [phone:03-000-1245].
אפשר לחייג גם [phone:+1 212 555 0128].
תאריך לידה [birthday:1991-11-23].
מספר תיק רפואי [health:IL93171].
שילמתי בכרטיס [card:4242424242424242].
הקובץ נמצא על [host:alef.lan].
כתובת השרת היא [ip:10.2.9.4].
סיסמה: [credential:ruach811].
בדוק את [host:gal.internal] היום.
המיקום הוא [coordinates:32.03124, 34.89123].
כתובת המכשיר [device:02:aa:18:34:cd:01].
אני גר ברחוב [address:ענני אור 17].
תזמין את מר [person:רימון].
המפתח [credential:sk-demoYam381] ישן.
מספר סידורי [device:YR819231].
נא להעביר אל [bank:DE89370400440532013000].
הוסיפו את [email:tal@geshem.example] לרשימה.
שם הפרויקט שלי [project:גלים].
אני עובד בחברת [organization:אור ירוק].
נסה את [ip:fd40::98] שוב.
ירושלים היא עיר.
התאריך הוא 2026-03-14.
המחיר 200 שקלים.
חשב 24 חלקי 6.
גרסה 3.5 זמינה.
"""
}
