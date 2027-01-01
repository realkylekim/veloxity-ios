import Foundation

extension ShieldDetector {
    private static let legal = #"(?:GmbH(?:\h*&\h*Co\.\h*KG)?|AG|KG|UG|SE|OHG|e\.\h*V\.|S\.?A\.?R\.?L\.?|SASU?|S\.?R\.?L\.?|S\.?p\.?A\.?|Ltda\.?|S\.?A\.?|S\.?L\.?|B\.?V\.?|N\.?V\.?|Ltd\.?|LLC|LLP|PLC|Inc\.?|Corp\.?|Co\.|Limited|Incorporated)"#
    private static let heads = #"(?:[ÉéE]cole(?: primaire)?|Collège|Lycée|Université|Schule|Grundschule|Gymnasium|Universität|Escuela|Colegio|Universidad|Scuola|Università|Escola|Colégio|Universidade|Basisschool|School|University|College|Institut(?:o|e|uut)?|Istituto|Fondation|Fundación|Fondazione|Fundação|Stichting|Stiftung|Association|Asociación|Associazione|Associação|Vereniging|Atelier|Taller|Officina|Oficina|Groupe|Éditions|Société|Grupo|Empresa|Compagnie|Banco|Banca|Banque|Bank|Hospital|Hôpital|Clinique|Klinik|Ospedale|Museum|Museo|Verlag|Verein|Studio|Foundation)"#
    private static let tails = #"(?:Group|Labs|Systems|Studios?|Foundation|Institute|Association|Logistics|Bank|Hospital|Clinic|University|College|Academy|School|Schule|Grundschule|Gymnasium|Verlag|Stiftung|Verein|Vereniging|Consulting|Partners|Industries|Technologies|Holdings|Works|École|Escuela|Scuola|Escola|Universität|Universidade|Klinik)"#
    private static let cap = #"\p{Lu}[\p{Latin}\p{M}\d’'&.-]{0,39}"#
    private static let link = #"(?:de|da|do|dos|das|di|del|della|du|des|le|les|la|el|van|von|der|den|of|the|&|und|en|et|y|e)"#
    private static let companies:[NSRegularExpression] = {
        let part = #"(?:"# + link + #"\h+){0,3}(?:[dl][’'])?"# + cap
        return [
            #"\b"# + cap + #"(?:\h+(?!(?:von|der|den|das)\h)"# + part + #"){0,4},?\h+(?:"# + legal + "|" + tails + #")(?![\p{Latin}\d])"#,
            #"\b(?:"# + heads + "|" + legal + #")\h+"# + part + #"(?:\h+"# + part + #"){0,3}"#,
            #"\b\p{Lu}[\p{Latin}-]{2,35}(?:schule|gymnasium|school|college|universität|klinikum)\b"#,
            #"\b[\p{Latin}]{2,32}\h+(?i:gmbh|sarl|srl|llc|ltda|ltd|s\.a\.|b\.v\.|e\.v\.)(?!\p{L})"#
        ].map { try! NSRegularExpression(pattern:$0) }
    }()
    private static let sentence = try! NSRegularExpression(pattern:#"(?<![\p{L}.])(\p{L}{4,})[.]\h+(?=\p{Lu})"#)
    private static let shortForms = ShieldLexicon.words("intl natl bros univ assoc corp dept prof grand gebr")
    private static let stops = ShieldLexicon.words("""
    mr mrs ms sir miss dr prof herr frau mme mlle monsieur madame señor señora sr sra sig sigra signora signor dhr mevr mevrouw meneer
    der die das den dem des mein meine unser ihre im ich wir bitte mein ein eine zum zur über am ist hat war hat heute jetzt dann laut an bei von für mit guten gute gutes schönen schöne liebe vielen gelbe danke hallo wer wann wie kannst bitte frag ruf
    the this these that those a an i my our your his her we you they it if is are was were do did does will would has have had could should please there dear hi hello hey new good happy merry thank thanks best open use send call reply compare find what who how meet tell ask contact bring let invite email message attn try buy read order check welcome next last on for by and from to with at in about
    je le les la une un ma mon mes ce cet c'est de des bon bonne belles bonjour salut cher chère merci chez en avec pour si tu il elle vous nous voici appeler appelle
    mi el los las una mi señor hola buenos buenas con por para soy ayer llama prueba compra da di del il lo una un mio per io buon buona ciao ho chiama avvisa meu minha vivo moro anote eu uma com um do das na no bom boa olá oi fale avise
    de het een mijn ik is was zijn heeft heb hij ze wij dit dat die wat wie bel vraag laat volgens voor op met van bij naar goed goede fijne hallo hoi
    """)
    private static let ordinary = ShieldLexicon.words("""
    mac pro max mini plus ultra lite air hd xl app watch ipad iphone macbook android windows google microsoft apple api chatgpt ios macos phone galaxy pixel team meeting sale support service update settings account office market version edition spring summer autumn winter break festival birthday morning evening afternoon night world christmas easter thanksgiving holiday year day friday monday tuesday wednesday thursday saturday sunday january february march april june july august september october november december
    lundi mardi mercredi jeudi vendredi samedi dimanche matin soir vacances noël année jour montag dienstag mittwoch donnerstag freitag samstag sonntag morgen abend tag nacht rosen weihnachten ostern jahr
    lunes martes miércoles jueves viernes sábado domingo días tardes navidad lunedì martedì mercoledì giovedì venerdì sabato domenica natale segunda terça quarta quinta sexta dia natal feira maandag dinsdag woensdag donderdag vrijdag zaterdag zondag pasen kerst
    area bay san santa los fresh orange juice fruits very much early late free download latest news mobile software online delivery valid public private national united states kingdom north south east west central station international global city weather general greetings beautiful nice morning great black white blue red yellow big small large little
    frohes frohe neuen neues neue neuer nachrichten informationen guten schöne schönen herzlichen alten roter rote grüner grünen schönes kleine kleiner große großen schönes danke alles liebe herzliche guten morgen salut nouvel bonne joyeux joyeuses
    paris london rome berlin hamburg roma torino milano amsterdam madrid barcelona tokyo boston york francisco angeles paulo
    """)

    /// A word of the language or a thing everybody knows.
    static func namesNobody(_ word:String) -> Bool { stops.contains(word) || ordinary.contains(word) && !ShieldLexicon.given.contains(word) }
    static func plausible(_ first:String,_ last:String) -> Bool {
        (!stops.contains(first) || first == "will") && (!ordinary.contains(first) || ShieldLexicon.given.contains(first))
            && (!ordinary.contains(last) || ShieldLexicon.given.contains(first) && ["white","black","rose","west","king","young","little"].contains(last))
            && !stops.contains(last)
    }
    private static let wordPattern = try! NSRegularExpression(pattern:#"[\p{Latin}\p{M}]+(?:['’-][\p{Latin}\p{M}]+)*"#)
    private static let particles = ShieldLexicon.words("de da del do dos das di della du des le la el van von der den ten ter zu zur al bin")
    private static let lowerStops = ShieldLexicon.words("""
    at came went called says said has can needs wants loves takes takes goes comes works lives goes here there again now home tomorrow today wants sent wrote told left joined time please go arrives called after invited arrived asks shared
    au est va veut vient chez demain arrive travaille sera hat kommt macht kann braucht ruft heute morgen geht und sagt bitte oder es mañana dice viene está trabaja vive llegó si è ha oggi domani lavora vuole arriva e já chegou vai vem mora trabalha mais da que foi é hoje morgen komt gaat zegt ook heeft werkt naar kan wil
    """)
    private static let ambiguousGiven = ShieldLexicon.words("""
    ben art august bill carol cat chase clay dawn drew elle faith floor frank grace grant guy hope iris joy june lily mark may miles nick olive oscar ray robin rock rose ruby sandy sky star summer sue sunny taylor tom will winter
    belle jour mars son alma flor luz rosa sol vera linda bas dan roos
    """)
    static func lowerPair(_ first:String,_ last:String) -> Bool {
        ShieldLexicon.given.contains(first) && !ambiguousGiven.contains(first) &&
            plausible(first,last) && !lowerStops.contains(last)
    }

    static func western(_ s:String,_ add:(ShieldKind,NSRange,Int)->Void) {
        let ns = s as NSString
        for (index,pattern) in companies.enumerated() {
            scan(pattern,s) { r,v in
                var range = r
                if index == 0 {
                    for part in v.split(whereSeparator:\.isWhitespace).dropLast() {
                        guard stops.contains(part.lowercased()) else { break }
                        let n = part.utf16.count+1
                        range.location += n; range.length -= n
                    }
                    guard range.length > (v.split(whereSeparator:\.isWhitespace).last?.utf16.count ?? 0) else { return }
                }
                // A full stop inside ends the sentence, unless the word is a short form: "Studio Duinveer. Call me".
                if index < 2 {
                    let text = ns.substring(with:range) as NSString
                    let ends = sentence.matches(in:text as String,range:NSRange(location:0,length:text.length)).filter {
                        !shortForms.contains(text.substring(with:$0.range(at:1)).lowercased())
                    }
                    if index == 1, let first = ends.first { range.length = NSMaxRange(first.range(at:1)); add(.organization,range,84); return }
                    if index == 0, let last = ends.last { range.location += NSMaxRange(last.range); range.length -= NSMaxRange(last.range) }
                }
                let dotted = v.hasSuffix("Co.") || v.dropLast().suffix(4).contains(".")
                if v.last == "." && (index == 1 || !dotted) { range.length -= 1 }
                add(.organization,range,index == 3 ? 78 : 84)
            }
        }
        struct Word { let start:Int, end:Int, raw:String, lower:String }
        let words = wordPattern.matches(in:s,range:NSRange(location:0,length:ns.length)).map { m in
            let word = ns.substring(with:m.range)
            return Word(start:m.range.location,end:NSMaxRange(m.range),raw:word,lower:word.lowercased())
        }
        func adjacent(_ j:Int) -> Bool {
            guard j < words.count, words[j].start == words[j-1].end+1 else { return false }
            return ns.character(at:words[j].start-1) == 32
        }
        for i in words.indices {
            let a = words[i], given = ShieldLexicon.given.contains(a.lower)
            let capital = a.raw.first?.isUppercase == true
            guard adjacent(i+1), a.raw.count > 1, capital || given else { continue }
            var j = i+1
            while j < i+4 && particles.contains(words[j].lower) && adjacent(j+1) { j += 1 }
            if j > i+1 && !given && !["van","von","de","del","da","di","dos"].contains(words[i+1].lower) { continue }
            let b = words[j], upper = b.raw.first?.isUppercase == true
            guard b.raw.count > 1, plausible(a.lower,b.lower) else { continue }
            if !capital || !upper {
                guard lowerPair(a.lower,b.lower),
                      !capital || upper, b.raw.count >= 3 else { continue }
            }
            if given && j == i+1 && adjacent(j+1) && words[j+1].raw.first?.isUppercase == true &&
                plausible(b.lower,words[j+1].lower) && !lowerStops.contains(words[j+1].lower) { j += 1 }
            var end = words[j].end
            if words[j].lower.hasSuffix("'s") || words[j].lower.hasSuffix("’s") { end -= 2 }
            add(.person,NSRange(location:a.start,length:end-a.start),given ? 73 : j > i+1 ? 57 : 44)
        }
    }

    private static let rtlOrg = try! NSRegularExpression(pattern:
        #"(?:شركة|جمعية|مجموعة|مؤسسة|مدرسة|جامعة|معهد|مصنع|مستشفى|بنك|مركز|مكتب|חברת|עמותת|קבוצת|קרן|אוניברסיטת|בנק|מכון|מרכז|בית ספר|בית חולים)\h+[\p{Arabic}\p{Hebrew}\p{M}׳״'-]+(?:\h+[\p{Arabic}\p{Hebrew}\p{M}׳״'-]+){0,2}"#)
    private static let rtlEnd = try! NSRegularExpression(pattern:
        #"(?:[א-ת׳״'-]+\h+){1,3}בע[״"׳']?מ|(?:[\p{Arabic}]+\h+){1,3}(?:ذ\.م\.م|ش\.م\.م|المحدودة)"#)
    private static let rtlTitle = try! NSRegularExpression(pattern:
        #"(?<![א-ת])(?:اسمي|يا|السيد(?:ة)?|(?:ال)?أستاذ(?:ة)?|الدكتور(?:ة)?|د\.|ابنتي|صديقي|صديقتي|المهندس(?:ة)?|שמי|מר|גברת|גב[׳']|ד[״"]ר|פרופ[׳']?|הבת שלי|חברי)\h+([\p{Arabic}\p{Hebrew}\p{M}׳'-]+(?:\h+[\p{Arabic}\p{Hebrew}\p{M}׳'-]+){0,2})"#)
    private static let rtlPair = try! NSRegularExpression(pattern:
        #"(?<![\p{Arabic}\p{Hebrew}])(?=([\p{Arabic}\p{Hebrew}\p{M}׳'-]{2,20}\h+[\p{Arabic}\p{Hebrew}\p{M}׳'-]{2,24}(?:\h+[\p{Arabic}\p{Hebrew}\p{M}׳'-]+)?))"#)
    static let rtlStops = ShieldLexicon.words("""
    يوم الجمعة السبت الأحد الاثنين الأحد الثلاثاء الأربعاء الخميس للجميع مبارك سعيدة طيبة صباح مساء أمس غدا اليوم هنا هناك على من إلى هذا هذه في عن قبل بعد خلف أمام عند بين هو هي الآن كان كانت ثم وقت خلال لم لن قد إلى الى مع حتى سوف شكرا جدا هل لا نعم أريد نريد كل تم لدى شارع قال قالت يقول يريد يعمل وصل اتصل اتصلت أرسل أرسلت ذهب حضرت جاء عاد ألغت أرسلت ارسلت كتب يكتب يطلب ترسل للموعد بالموعد
    של עם את על אל גם או אם אבל לא כן זה זאת אני הוא היא אנחנו היום עכשיו מחר כאן תודה בבקשה מי מה יש אין הגיע הגיעה אמר אמרה רוצה גר עובד עובדת נדחה נדחתה אישר אישרה נפתח נפתחה סגר הודיע הודיעה כתב שלח חזר קיבל קיבלה התקשר התקשרה ליד מול רחוב לפני אחרי אצל עבור בוקר טוב ערב מאוד עוד חדש בית זמן כמה דקות אנשים ראשון שלישי רביעי חמישי שישי שבת
    """)
    private static let compoundNames = ShieldLexicon.words("عبد أبو ابو أم ابن بن بنت آل אל בן בת בר אבו")
    static func rtl(_ s:String,_ add:(ShieldKind,NSRange,Int)->Void) {
        for (index,pattern) in [rtlOrg,rtlEnd,rtlTitle,rtlPair].enumerated() {
            scan(pattern,s) { r,v in
                let words = v.split(whereSeparator:\.isWhitespace)
                let parts = words.map(String.init)
                guard let first = parts.first else { return }
                if index == 1 {
                    let count = parts.count > 2 && !rtlStops.contains(parts[parts.count-3]) ? 3 : 2
                    let n = v[words[parts.count-count].startIndex...].utf16.count
                    add(.organization,NSRange(location:NSMaxRange(r)-n,length:n),85)
                    return
                }
                if index == 3 {
                    guard ShieldLexicon.given.contains(first) else { return }
                    if ShieldLexicon.ambiguous.contains(first) {
                        let prefix = before(r,s as NSString,12)
                        if ["عيد ","صباح ","مساء ","يوم ","שבת ","יום ","בוקר ","ערב "].contains(where:prefix.hasSuffix) { return }
                    }
                }
                let joined = compoundNames.contains(first) || parts.count > 1 && compoundNames.contains(parts[1])
                let limit = index == 0 ? (first == "בית" ? 4 : 3) : (joined ? 3 : 2)
                var count = 1
                while count < min(limit,parts.count) && !rtlStops.contains(parts[count]) { count += 1 }
                guard count >= 2 || index == 2 && !rtlStops.contains(first) else { return }
                // In בחברת the preposition is attached to the label.
                let attached = index == 0 && first == "חברת" && r.location > 0 &&
                    (s as NSString).character(at:r.location-1) == 0x05d1
                let skip = attached ? v[..<words[1].startIndex].utf16.count : 0
                let n = v[..<words[count-1].endIndex].utf16.count
                add(index < 2 ? .organization : .person,NSRange(location:r.location+skip,length:n-skip),index == 0 ? 84 : index == 2 ? 81 : 74)
            }
        }
    }
}
