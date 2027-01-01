import Foundation

extension ShieldDetector {
    // A house number is mandatory. A unit can follow only a complete street address.
    private static let streets:[NSRegularExpression] = {
        let unit = #"(?:\h*,?\h*(?:[#]\h*[\dA-Z-]+|(?:apartamento|apartment|apto|apt|suite|unit|flat|room|floor|fl|ste|étage|app(?:artement)?|bâtiment|bât|porte|whg|wohnung|stock|og|piso|planta|puerta|depto|piano|int(?:erno)?|scala|andar|bloco|sala|verdieping|bus|kamer)\.?\h*[\dA-Z][\dA-Z/-]*(?!\p{L})|\d+(?:st|nd|rd|th|e|ème|er|°|º|ª|\.)?\h*(?:floor|fl|étage|stock|og|piso|piano|andar|verdieping|izq|dcha)\b|\d+[ºª°]\h*[A-Z]?\b)){0,3}"#
        let num = #"\d{1,6}(?:[-/]\d{1,5})?(?:[a-z](?!\p{L})|\h+bis\b)?"#
        let word = #"[a-zÀ-ž][a-zÀ-ž’.'-]{0,35}"#
        return [
            #"\b(?:(?:apartment|apt|flat|unit|suite)\.?\h+[\dA-Z-]{1,8},?\h+)?"# + num + #"\h+(?:[NSEW]{1,2}\.?\h+)?(?:(?:"# + word + #"|\d+(?:st|nd|rd|th))\h+){1,5}(?:street|st|avenue|ave|road|rd|lane|ln|boulevard|blvd|drive|dr|way|court|ct|terrace|parkway|pkwy|place|pl|circle|trail|highway|crescent|close|square)\b(?:\h+(?-i:[NSEW]{1,2})\b)?(?:\.(?=,|\h+(?:apt|suite|unit|flat)))?"# + unit,
            #"\b"# + num + #",?\h+(?:rue|avenue|av\.?|boulevard|bd|chemin|allée|allee|impasse|quai|route|place|cours|passage|square|faubourg)\h+(?-i:(?:(?:de|du|des|le|la|les|au|aux|et|sur|en|d['’]|l['’])\h+){0,3}(?:[dl]['’])?[\p{Latin}0-9][\p{Latin}\d’'-]*(?:\h+(?:(?:de|du|des|la|le|et|en|sur)\h+){0,2}\p{Lu}[\p{Latin}’'-]+){0,4})"# + unit,
            #"\b(?:calle|c/|plaza|avenida|av\.?|paseo|camino|carretera|rambla|vía|via|viale|piazza|piazzale|corso|vicolo|largo|strada|rua|travessa|alameda|estrada|praça|rodovia|rue|quai|boulevard|chaussée|avenue)\h+"# + word + #"(?:\h+"# + word + #"){0,6},?\h+(?:(?:n[.º°o]*|número|num\.)\h*)?"# + num + unit,
            #"\b(?:[a-zÀ-ž][a-zÀ-ž.'-]{1,50}(?:straße|strasse|str\.|platz|allee|weg|ring|gasse|ufer|damm|steig|markt|chaussee|straat|laan|plein|kade|gracht|dijk|singel|steeg|pad|hof|park|wal|baan|dreef)|(?-i:\p{Lu}\p{Latin}+(?:\h+\p{Lu}\p{Latin}+)?\h+(?:Straße|Strasse|Weg|Platz|Allee|Gasse|Ring|Laan|Straat)))\h+"# + num + unit,
            #"(?:شارع|طريق|زقاق|جادة|ميدان|ساحة|حارة)\h+(?:[\p{Arabic}\p{M}-]+\h+){1,5}(?:رقم\h+)?\d+(?:[-/]\d+)?(?:[،,]?\h+(?:(?:ال)?(?:طابق|دور|شقة|مبنى|عمارة|منزل|بناية|غرفة))\h+(?:رقم\h+)?(?:\d+|الأول|الثاني|الثالث|الرابع|الخامس)){0,3}"#,
            #"(?:רחוב|רח[׳']|דרך|סמטת|שדרות|שד[׳']|כיכר)\h+(?:[\p{Hebrew}׳״'-]+\h+){1,5}\d+(?:[/\-]\d+|[א-ת])?(?:,?\h+(?:קומה|דירה|כניסה|בניין|יחידה|חדר)\h+(?:\d+|[א-ת]\b)){0,3}"#,
            #"(?:[가-힣]{1,10}(?:시|도|구|군|읍|면|리)\h+){0,4}[가-힣\d·]{1,20}(?:대로|로|길)\h*(?:\d+번?길\h*)?\d+(?:-\d+)?(?:,?\h*\d+(?:동|층|호실|호)){0,4}"#
        ].map { try! NSRegularExpression(pattern:$0,options:.caseInsensitive) }
    }()

    private static let hanStreet = try! NSRegularExpression(pattern:
        #"[\p{Han}々ヶァ-ヿ]{1,28}?(?:(?:大道|大街|路|街|道|巷|弄)(?:[一二三四五六七八九十\d]+段)?(?:\d+[巷弄]){0,3}\h*\d+(?:之\d+|[-－]\d+)?[號号](?:之[一二三四五六七八九十\d]+)?(?:\h*(?:地下|B)?[一二三四五六七八九十\dA-Z-]+(?:单元|單元|栋|棟|幢|座|室|楼|樓|层|層|F|弄|房)(?:之[一二三四五六七八九十\d]+)?){0,5}|(?:\d+丁目)?\d+(?:番地?(?:の?\d+号?)?|[-ー－−]\d+(?:[-ー－−]\d+)?|号)(?:\h*\d+(?:階|号室|F)){0,3})"#)

    static func addresses(_ s:String,_ add:(ShieldKind,NSRange,Int)->Void) {
        guard s.utf8.contains(where:{ (48...57).contains($0) || $0 == 0xd9 || $0 == 0xdb || $0 == 0xef }) else { return }
        for rule in streets {
            scan(rule,s) { r,v in
                guard !v.hasPrefix("프로 ") else { return }
                var range = r
                if v.hasPrefix("רחוב "), r.location > 0, (s as NSString).character(at:r.location-1) == 0x05d1 {
                    range.location += 5; range.length -= 5
                }
                if v.last == "." { range.length -= 1 }
                add(.address,range,89)
            }
        }
        scan(hanStreet,s) { r,v in
            let value = hanTail(v)
            guard value.first?.isLetter == true,
                  value.contains(where:{ "路街巷弄道町市区區県都村番".contains($0) }) || value.contains("丁目") || value.filter({ "-ー－−".contains($0) }).count >= 2 && value.filter(\.isNumber).count <= 8 else { return }
            add(.address,NSRange(location:NSMaxRange(r)-value.utf16.count,length:value.utf16.count),89)
        }
    }
}
