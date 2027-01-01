import CoreLocation
import Foundation
import MapKit

/// Pictures and maps inside an answer. The model says where one would help and what it should show; the app then looks
/// for the real thing. What cannot be found leaves no trace, and nothing is ever drawn from a guess.
@MainActor enum AnswerArt {
    nonisolated static let key = "answers.art"
    static var on:Bool { UserDefaults.standard.object(forKey:key) as? Bool ?? true }
    /// Only when the app may go online for an answer at all.
    static var usable:Bool { on && !HybridRuntime.offline && ManagedAccess.current == .unmanaged && BrowserSettings.load().mode != .disabled }

    nonisolated static let guide = """
        Show things when seeing them helps, each on a line of its own where it belongs in the answer.
        [[pictures: NAME; NAME]] shows real photos. Use it for people, places, buildings, animals, plants, food, art and products. One name gives several photos of it. Give at most 6 names, as the English Wikipedia titles them.
        [[map: PLACE, CITY; PLACE, CITY]] shows places on a map. Use it when the reader wants to know where something is or plans to go there.
        A fenced block named chart shows numbers you really have, as JSON: {"type":"line, bar, row, area or pie","title":"","unit":"","labels":[],"series":[{"name":"","values":[]}],"source":""}.
        A fenced block named mermaid shows a process, a structure or an order of events.
        The app finds the pictures and places, so never write their addresses and never mention these lines. Leave them out of small talk, private matters and code.
        """

    struct Wish:Equatable, Sendable { enum Kind:String, Sendable { case pictures, map }; var kind:Kind, names:[String], line:String }
    nonisolated static func wishes(_ text:String) -> [Wish] {
        var fenced = false
        return text.split(separator:"\n",omittingEmptySubsequences:false).compactMap { row in
            if row.drop(while:{ $0 == " " }).hasPrefix("```") { fenced.toggle() }
            guard !fenced, let hit = row.firstMatch(of:/^\s*(?:[-*]\s+)?\[\[\s*(pictures|map)\s*[:：]\s*([^\]]+)\]\]\s*$/.ignoresCase()) else { return nil }
            let names = hit.2.split(whereSeparator:{ ";；|".contains($0) }).map { $0.trimmingCharacters(in:.whitespaces) }.filter { (2...90).contains($0.count) }
            return Wish(kind:hit.1.lowercased() == "map" ? .map : .pictures,names:Array(names.prefix(6)),line:String(row))
        }
    }

    /// Puts what was found in place of what was asked for. `aside` asks a small model on the phone, which is not
    /// expected to write such lines by itself.
    static func settle(_ text:String,question:String,leaks:(String) async -> Bool,aside:((String) async -> String?)?) async -> String {
        var text = text, asked = wishes(text)
        if asked.isEmpty, let aside, usable, text.count > 160, !text.contains("```"), !text.contains("$$") { (text,asked) = await place(text,question,aside) }
        guard !asked.isEmpty else { return text }
        let tor = BrowserSettings.load().throughTor
        var found:[String:String] = [:]
        if usable {
            for wish in asked.prefix(4) where found[wish.line] == nil {
                guard !Task.isCancelled else { break }
                var names:[String] = []
                for name in wish.names where await !leaks(name) { names.append(name) }
                guard !names.isEmpty else { continue }
                let answer = await limited(tor ? 40 : 24) { wish.kind == .map ? await spots(names,tor:tor) : await pictures(names,like:text) }
                found[wish.line] = answer ?? ""
            }
        }
        var rows = text.components(separatedBy:"\n")
        for (index,row) in rows.enumerated() where asked.contains(where:{ $0.line == row }) { rows[index] = found[row] ?? "" }
        return rows.joined(separator:"\n").replacing(/\n{3,}/,with:"\n\n").trimmingCharacters(in:.newlines)
    }
    private static func limited(_ seconds:Double,_ work:@escaping @MainActor () async -> String?) async -> String? {
        let job = Task { await work() }
        let clock = Task { try? await Task.sleep(for:.seconds(seconds)); job.cancel() }
        defer { clock.cancel() }
        return await withTaskCancellationHandler { await job.value } onCancel:{ job.cancel() }
    }

    /// One short question. Only names that stand in the text count, so nothing new can slip in.
    private static func place(_ text:String,_ question:String,_ aside:(String) async -> String?) async -> (String,[Wish]) {
        let ask = """
            Question: \(question.prefix(300))
            Answer: \(text.prefix(900))

            Would photos or a map help the reader here? Photos fit when the answer is about a person, place, building, animal, plant, food or work of art. A map fits when it is about where places are.
            Copy names exactly from the text. Write only these lines, or only the word none:
            photos: NAME; NAME
            map: NAME; NAME
            city: the one city or region all of them are in
            """
        guard let said = await aside(ask) else { return (text,[]) }
        let whole = (question + "\n" + text).lowercased()
        var rows = text.components(separatedBy:"\n"), wishes:[Wish] = [], firsts:[String:String] = [:]
        let city = said.firstMatch(of:/(?im)^\W*city\s*[:：]\s*([^\n;,，；]{2,40})$/).map { $0.1.trimmingCharacters(in:CharacterSet(charactersIn:" .。*\"'“”「」")) }.flatMap { whole.contains($0.lowercased()) ? $0 : nil }
        for line in said.split(separator:"\n").prefix(5) {
            guard let hit = line.firstMatch(of:/^\W*(photos|map)\s*[:：]\s*(.+)$/.ignoresCase()) else { continue }
            let kind:Wish.Kind = hit.1.lowercased() == "map" ? .map : .pictures
            var names = hit.2.split(whereSeparator:{ ";；,，、".contains($0) }).map { $0.trimmingCharacters(in:CharacterSet(charactersIn:" .。*\"'“”「」")) }.filter { $0.count > 1 && $0.lowercased() != "none" && whole.contains($0.lowercased()) }
            guard !names.isEmpty, !wishes.contains(where:{ $0.kind == kind }) else { continue }
            let first = names[0].lowercased()
            // “Where are these two?” answered with only their city: the ones that were pictured are what belongs on the map.
            if kind == .map, names.count == 1, let city, same(names[0],city), let seen = wishes.first(where:{ $0.kind == .pictures }) { names = seen.names.filter { !same($0,city) }.prefix(3) + names }
            let asked = names.prefix(4).map { name in
                let name = original(name,in:text)
                return kind == .map && city != nil && !same(name,city!) ? name + ", " + city! : name
            }
            let line = "[[\(kind.rawValue): \(asked.joined(separator:"; "))]]"
            wishes.append(Wish(kind:kind,names:asked,line:line))
            firsts[line] = first
        }
        // Photos follow the first paragraph. A map follows the paragraph that names its first place.
        func after(_ start:Int) -> Int { rows[start...].firstIndex { $0.trimmingCharacters(in:.whitespaces).isEmpty } ?? rows.count }
        for wish in wishes.sorted(by:{ $0.kind == .map && $1.kind != .map }) {
            let first = wish.kind == .pictures ? rows.firstIndex { !$0.isEmpty && !$0.hasPrefix("#") } : rows.firstIndex { $0.lowercased().contains(firsts[wish.line] ?? "") }
            let at = after(first ?? 0)
            rows.insert(contentsOf:["",wish.line,""],at:at)
        }
        return (rows.joined(separator:"\n"),wishes)
    }

    /// Small models spell foreign names wrong but know how they are written at home, as in “Kiyosu Temple (清水寺)”.
    nonisolated static func original(_ name:String,in text:String) -> String {
        guard let at = text.range(of:name,options:.caseInsensitive),
              let hit = text[at.upperBound...].prefix(40).prefixMatch(of:/\**\s*[(（]\s*([^()（）,，]{2,20})\s*[)）]/),
              hit.1.unicodeScalars.contains(where:{ $0.value > 0x2E80 }), !name.unicodeScalars.contains(where:{ $0.value > 0x2E80 }) else { return name }
        return String(hit.1)
    }

    // MARK: Pictures, from Wikipedia and Wikimedia Commons

    private static let plain:URLSession = {
        let set = URLSessionConfiguration.ephemeral
        set.httpShouldSetCookies = false
        set.timeoutIntervalForRequest = 8
        set.httpAdditionalHeaders = ["User-Agent":"Veloxity/1.0 (iOS)"]
        return .guarded(set)
    }()
    /// Wikipedia says when it has had enough. Nothing is asked again before then.
    private static var quiet = Date.distantPast
    /// Wikipedia asked for a pause that is not over.
    static var resting:Bool { quiet > .now }
    private static func json(_ host:String,_ query:[String:String],path:String = "/w/api.php") async -> [String:Any]? {
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.path = path
        parts.queryItems = query.isEmpty ? nil : (query.merging(["action":"query","format":"json","formatversion":"2"]) { mine,_ in mine }).map { URLQueryItem(name:$0.key,value:$0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let url = parts.url, let session = try? await PictureStore.route() ?? plain else { return nil }
        for _ in 0..<3 {
            let pause = quiet.timeIntervalSinceNow
            guard pause < 12 else { return nil }
            if pause > 0 { try? await Task.sleep(for:.seconds(pause)) }
            guard !Task.isCancelled, let (data,answer) = try? await session.data(from:url), let answer = answer as? HTTPURLResponse else { return nil }
            if answer.statusCode == 200 { return try? JSONSerialization.jsonObject(with:data) as? [String:Any] }
            guard answer.statusCode == 429 || answer.statusCode == 503 else { return nil }
            quiet = .now + min(3600,max(2,Double(answer.value(forHTTPHeaderField:"Retry-After") ?? "") ?? 60) + 0.5)
        }
        return nil
    }
    struct Page:Sendable { var host:String, title:String, shown:String, image:String?, place:CLLocationCoordinate2D?, item:String? }
    nonisolated private static func same(_ a:String,_ b:String) -> Bool { fits(a,b) || fits(b,a) }
    nonisolated private static func exact(_ a:String,_ b:String) -> Bool { fits(a,b) && fits(b,a) }
    /// Whether a title says everything that was asked for. “Kiyosu” is a town, not the Kiyosu Temple.
    nonisolated static func fits(_ title:String,_ name:String) -> Bool {
        let fold = { (text:String) in text.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:nil).applyingTransform(StringTransform("Hant-Hans"),reverse:false)?.filter { $0.isLetter || $0.isNumber } ?? text }
        let title = fold(title), name = fold(name)
        return !name.isEmpty && title.contains(name)
    }
    /// The article about exactly this. A near miss is not used, because a wrong face is worse than none.
    private static var read:[String:Page] = [:]
    private static func page(_ name:String,_ language:String) async -> Page? {
        if let known = read[language + name] { return known }
        let found = await look(name,language)
        if let found { if read.count > 200 { read = [:] }; read[language + name] = found }
        return found
    }
    private static func look(_ name:String,_ language:String) async -> Page? {
        let reader = Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"
        let wants = ["prop":"pageimages|coordinates|langlinks|pageprops","piprop":"name","ppprop":"disambiguation|wikibase_item","lllang":reader,"redirects":"1","converttitles":"1"]
        for tongue in language == "en" ? ["en"] : [language,"en"] {
            let host = tongue + ".wikipedia.org"
            for query in [["titles":name],["generator":"search","gsrsearch":name,"gsrlimit":"1"]] {
                guard let found = ((await json(host,wants.merging(query) { $1 }))?["query"] as? [String:Any])?["pages"] as? [[String:Any]], let page = found.first, page["missing"] == nil, page["invalid"] == nil,
                      (page["pageprops"] as? [String:Any])?["disambiguation"] == nil, let title = page["title"] as? String else { continue }
                if query["titles"] == nil, !fits(title,name) { continue }
                let point = (page["coordinates"] as? [[String:Any]])?.first
                let place = (point?["lat"] as? Double).flatMap { lat in (point?["lon"] as? Double).map { CLLocationCoordinate2D(latitude:lat,longitude:$0) } }
                return Page(host:host,title:title,shown:((page["langlinks"] as? [[String:Any]])?.first?["title"] as? String) ?? title,image:page["pageimage"] as? String,place:place,item:(page["pageprops"] as? [String:Any])?["wikibase_item"] as? String)
            }
        }
        return nil
    }
    /// Many articles outside English give no place of their own. Wikidata keeps it for all languages.
    private static func place(_ page:Page) async -> CLLocationCoordinate2D? {
        if let place = page.place { return place }
        guard let item = page.item, let claims = (await json("www.wikidata.org",["action":"wbgetclaims","entity":item,"property":"P625"]))?["claims"] as? [String:Any],
              let first = (claims["P625"] as? [[String:Any]])?.first, let value = ((first["mainsnak"] as? [String:Any])?["datavalue"] as? [String:Any])?["value"] as? [String:Any],
              let latitude = value["latitude"] as? Double, let longitude = value["longitude"] as? Double else { return nil }
        return CLLocationCoordinate2D(latitude:latitude,longitude:longitude)
    }
    private static func tongue(_ text:String) -> String {
        // The guide asks for English titles. A model on the phone copies them from its own text.
        guard text.unicodeScalars.contains(where:{ $0.value > 0x2E80 }) else { return "en" }
        if text.contains(where:{ ("\u{3040}"..."\u{30FF}").contains($0) }) { return "ja" }
        return text.contains(where:{ ("\u{AC00}"..."\u{D7A3}").contains($0) }) ? "ko" : "zh"
    }
    private static func pictures(_ names:[String],like text:String) async -> String? {
        var files:[(file:String,name:String)] = []
        if names.count == 1 {
            guard let page = await page(names[0],tongue(names[0])) else { return nil }
            let list = await json(page.host,[:],path:"/api/rest_v1/page/media-list/" + page.title.replacingOccurrences(of:" ",with:"_"))
            var all = (list?["items"] as? [[String:Any]] ?? []).filter { $0["type"] as? String == "image" && $0["showInGallery"] as? Bool == true }.compactMap { $0["title"] as? String }.map { String($0.dropFirst(5)) }
            if let lead = page.image { let clean = lead.replacingOccurrences(of:"_",with:" "); all.removeAll { $0.replacingOccurrences(of:"_",with:" ") == clean }; all.insert(lead,at:0) }
            files = all.filter(photo).prefix(12).map { ($0,page.shown) }
        } else {
            for name in names { if let page = await page(name,tongue(name)), let image = page.image, photo(image) { files.append((image,page.shown)) } }
        }
        guard !files.isEmpty else { return nil }
        let info = (await json("commons.wikimedia.org",["titles":files.map { "File:" + $0.file }.joined(separator:"|"),"prop":"imageinfo","iiprop":"url|extmetadata|size|mime","iiurlwidth":"1280","iiextmetadatafilter":"Artist|LicenseShortName"]))?["query"] as? [String:Any]
        var seen:[String:[String:Any]] = [:]
        for page in info?["pages"] as? [[String:Any]] ?? [] { if let title = page["title"] as? String, let one = (page["imageinfo"] as? [[String:Any]])?.first { seen[title.replacingOccurrences(of:"_",with:" ")] = one } }
        let lines = files.compactMap { item -> String? in
            guard let one = seen["File:" + item.file.replacingOccurrences(of:"_",with:" ")], let raw = one["thumburl"] as? String, var url = URLComponents(string:raw), url.host?.hasSuffix(".wikimedia.org") == true,
                  (one["width"] as? Int ?? 0) >= 480, ["image/jpeg","image/png","image/webp"].contains(one["mime"] as? String ?? "") else { return nil }
            let about = one["extmetadata"] as? [String:[String:Any]] ?? [:]
            let artist = (about["Artist"]?["value"] as? String ?? "").replacing(/<[^>]+>/,with:"").replacingOccurrences(of:"&amp;",with:"&").split(whereSeparator:\.isWhitespace).joined(separator:" ")
            // Where a visitor came from is nobody's business.
            url.query = nil
            url.fragment = "credit=" + [String(artist.prefix(80)),about["LicenseShortName"]?["value"] as? String ?? "","Wikimedia Commons"].filter { !$0.isEmpty }.joined(separator:", ")
            guard let address = url.string?.replacingOccurrences(of:"(",with:"%28").replacingOccurrences(of:")",with:"%29") else { return nil }
            return "![\(item.name.replacing(/[\[\]]/,with:""))](\(address))"
        }
        return lines.isEmpty ? nil : "\n" + lines.joined(separator:"\n") + "\n"
    }
    /// Emblems, maps and signatures are files of an article too, but they are not what someone wants to see.
    nonisolated static func photo(_ file:String) -> Bool {
        let name = file.lowercased()
        return [".jpg",".jpeg",".png",".webp"].contains { name.hasSuffix($0) } && !["logo","flag","seal","map","locator","icon","signature","coat_of_arms","coat of arms","diagram","symbol","emblem","chart","wikimedia","commons-"].contains { name.contains($0) }
    }

    // MARK: Places

    /// Shops everywhere are named after famous streets, so a place is looked for around the town it is said to be in.
    private static func spots(_ names:[String],tor:Bool) async -> String? {
        var lines:[(text:String,town:Bool)] = [], towns:[String:CLLocationCoordinate2D] = [:]
        func far(_ a:CLLocationCoordinate2D,_ b:CLLocationCoordinate2D) -> Double { CLLocation(latitude:a.latitude,longitude:a.longitude).distance(from:CLLocation(latitude:b.latitude,longitude:b.longitude)) }
        for name in names {
            let parts = name.split(whereSeparator:{ ",，".contains($0) }).map { $0.trimmingCharacters(in:.whitespaces) }
            guard var shown = parts.first else { continue }
            var place:CLLocationCoordinate2D?
            if parts.count > 1 {
                let town = parts.dropFirst().joined(separator:", ")
                if towns[town] == nil { if let page = await page(town,tongue(town)) { towns[town] = await Self.place(page) } }
                // Apple answers “Kyoto” with a restaurant of that name where its map does not reach Japan. Only the very name counts.
                if towns[town] == nil, !tor { towns[town] = (try? await MapSource.find(town,limit:3))?.first { exact($0.name ?? "",town) }?.location.coordinate }
                // Without the town there is no telling whether a place is the right one.
                guard towns[town] != nil else { continue }
            }
            let near = parts.count > 1 ? towns[parts.dropFirst().joined(separator:", ")] : towns.values.first
            // Apple's search goes out directly, so with Tor on the place comes from Wikipedia alone.
            if !tor, let near, let hit = try? await MapSource.find(parts[0],near:near,limit:4).first(where:{ far($0.location.coordinate,near) < 60_000 && fits($0.name ?? "",parts[0]) }) { place = hit.location.coordinate; shown = hit.name ?? shown }
            if place == nil, let page = await page(parts[0],tongue(parts[0])), let found = await Self.place(page), near.map({ far(found,$0) < 60_000 }) ?? true { place = found; shown = page.shown }
            if place == nil, !tor, near == nil, let hit = try? await MapSource.find(name,limit:1).first, exact(hit.name ?? "",parts[0]) { place = hit.location.coordinate; shown = hit.name ?? shown }
            guard let place, CLLocationCoordinate2DIsValid(place) else { continue }
            if towns.isEmpty { towns[name] = place }
            let posix = Locale(identifier:"en_US_POSIX")
            lines.append(("![\(shown.replacing(/[\[\]]/,with:""))](geo:\(String(format:"%.5f",locale:posix,place.latitude)),\(String(format:"%.5f",locale:posix,place.longitude)))",parts.count == 1 && names.contains { $0.hasSuffix(", " + name) }))
        }
        // The town itself is only shown when nothing in it was found.
        let inside = lines.filter { !$0.town }, all = (inside.isEmpty ? lines : inside).map(\.text)
        return all.isEmpty ? nil : "\n" + all.joined(separator:"\n") + "\n"
    }
}
