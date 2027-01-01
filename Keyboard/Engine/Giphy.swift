import Foundation
import Security

/// The GIF library people can search from the keyboard. It is off until someone turns it on. A request carries the words
/// that were searched for, the language and the key of the app, and nothing about the person or what they are writing.
enum Giphy {
    struct Picture:Equatable, Sendable {
        let id:String, title:String
        /// A light copy to look at, one in the older format, and the one that is sent.
        let preview:URL, plain:URL, full:URL
        let shape:CGSize
    }
    struct Page:Sendable { var pictures:[Picture] = []; var next:Int? }
    enum Fault:Error, Equatable, Sendable { case offline, key, busy, other }

    // MARK: Asking

    static let step = 24
    static func request(_ words:String,from:Int,language:String,key:String) -> URLRequest {
        let words = String(words.trimmingCharacters(in:.whitespacesAndNewlines).prefix(50))
        var parts = URLComponents(string:"https://api.giphy.com/v1/gifs/" + (words.isEmpty ? "trending" : "search"))!
        parts.queryItems = [URLQueryItem(name:"api_key",value:key)]
        if !words.isEmpty {
            parts.queryItems?.append(URLQueryItem(name:"q",value:words))
            if let code = code(language) { parts.queryItems?.append(URLQueryItem(name:"lang",value:code)) }
        }
        parts.queryItems? += [URLQueryItem(name:"limit",value:String(step)),URLQueryItem(name:"offset",value:String(from)),URLQueryItem(name:"rating",value:"pg"),
                              URLQueryItem(name:"fields",value:"id,title,alt_text,images.fixed_width,images.downsized")]
        // A plus sign would arrive as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return URLRequest(url:parts.url!,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
    }
    /// The library names its languages in its own way.
    static func code(_ language:String) -> String? {
        let whole = Locale.Language(identifier:language), short = whole.languageCode?.identifier ?? language
        switch short {
        case "zh", "yue": return whole.maximalIdentifier.contains("Hant") ? "zh-TW" : "zh-CN"
        case "fil": return "tl"
        case "nb", "nn": return "no"
        default: return ["en","es","pt","id","fr","ar","tr","th","vi","de","it","ja","ru","ko","pl","nl","ro","hu","sv","cs","hi","bn","da","fa","tl","fi","he","ms","no","uk"].contains(short) ? short : nil
        }
    }
    static func read(_ data:Data,from:Int) throws -> Page {
        struct Answer:Decodable {
            struct Item:Decodable { let id:String; let title:String?; let alt_text:String?; let images:Images }
            struct Images:Decodable { let fixed_width:File?; let downsized:File? }
            struct File:Decodable { let url:String?; let webp:String?; let width:String?; let height:String? }
            struct Range:Decodable { let total_count:Int?; let count:Int? }
            let data:[Item]; let pagination:Range?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self,from:data) else { throw Fault.other }
        let found = answer.data.compactMap { item -> Picture? in
            guard let small = item.images.fixed_width, let plain = address(small.url), let full = address(item.images.downsized?.url) ?? Optional(plain) else { return nil }
            let wide = Double(small.width ?? "") ?? 200, high = Double(small.height ?? "") ?? 200
            guard wide > 0, high > 0 else { return nil }
            let name = [item.alt_text,item.title].compactMap { $0 }.first { !$0.isEmpty } ?? "GIF"
            return Picture(id:item.id,title:name,preview:address(small.webp) ?? plain,plain:plain,full:full,shape:CGSize(width:wide,height:high))
        }
        let end = from + (answer.pagination?.count ?? answer.data.count), more = !answer.data.isEmpty && end < (answer.pagination?.total_count ?? end) && end < 480
        return Page(pictures:found,next:more ? end : nil)
    }
    static func allows(_ url:URL) -> Bool { let host = url.host()?.lowercased() ?? ""; return url.scheme == "https" && (host == "giphy.com" || host.hasSuffix(".giphy.com")) }
    private static func address(_ text:String?) -> URL? { text.flatMap(URL.init(string:)).flatMap { allows($0) ? $0 : nil } }

    // MARK: The line

    /// Speaks to the library alone, checks its certificate as the app does, and keeps nothing on disk.
    private final class Watch:NSObject,URLSessionTaskDelegate,Sendable {
        func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling,nil) }
            return await Certificates.judge(trust) == .fine ? (.performDefaultHandling,nil) : (.cancelAuthenticationChallenge,nil)
        }
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest) async -> URLRequest? { request.url.map(Giphy.allows) == true ? request : nil }
    }
    private static let line:URLSession = {
        let set = URLSessionConfiguration.ephemeral
        set.urlCache = nil
        set.httpCookieStorage = nil
        set.httpShouldSetCookies = false
        set.timeoutIntervalForResource = 40
        return URLSession(configuration:set,delegate:Watch(),delegateQueue:nil)
    }()
    static func load(_ request:URLRequest) async throws -> Data {
        do {
            let (data,answer) = try await line.data(for:request)
            switch (answer as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200..<300: return data
            case 401, 403: throw Fault.key
            case 429: throw Fault.busy
            default: throw Fault.other
            }
        }
        catch let fault as Fault { throw fault }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as URLError { throw [.notConnectedToInternet,.networkConnectionLost,.timedOut,.cannotFindHost,.cannotConnectToHost,.dataNotAllowed].contains(error.code) ? Fault.offline : Fault.other }
    }

    // MARK: The key

    /// A build brings the key of whoever publishes it. Where it has none, someone can use their own.
    static var built:String { let key = Bundle.main.object(forInfoDictionaryKey:"GiphyKey") as? String ?? ""; return key.hasPrefix("$(") ? "" : key.trimmingCharacters(in:.whitespaces) }
    static var key:String? { let key = built.isEmpty ? own : built; return key.isEmpty ? nil : key }
    private static let place:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"veloxity.keyboard.giphy",kSecAttrAccount as String:"key",kSecAttrAccessGroup as String:KeyboardShare.group]
    static var own:String {
        var found:CFTypeRef?
        guard SecItemCopyMatching(place.merging([kSecReturnData as String:true]) { a,_ in a } as CFDictionary,&found) == errSecSuccess, let data = found as? Data else { return "" }
        return String(data:data,encoding:.utf8) ?? ""
    }
    @discardableResult static func keep(_ key:String) -> Bool {
        SecItemDelete(place as CFDictionary)
        let key = key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !key.isEmpty else { return true }
        return SecItemAdd(place.merging([kSecValueData as String:Data(key.utf8),kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { a,_ in a } as CFDictionary,nil) == errSecSuccess
    }
}

/// What the keyboard shows of the library now: what is popular, or what was searched for, page by page.
@MainActor final class GiphyFeed {
    enum State:Equatable { case idle, loading, ready, failed(Giphy.Fault) }
    private(set) var pictures:[Giphy.Picture] = []
    private(set) var words = "", state = State.idle
    /// The number of pictures that were there before.
    var onChange:((Int)->Void)?
    private var next:Int?, task:Task<Void,Never>?, language = "", at = Date.distantPast
    private let load:(URLRequest) async throws -> Data
    init(load:@escaping (URLRequest) async throws -> Data = Giphy.load) { self.load = load }

    func show(_ words:String,language:String) {
        // Going back and forth does not ask again for what is still here.
        if words == self.words, state == .loading || state == .ready && !pictures.isEmpty && Date().timeIntervalSince(at) < 900 { return }
        self.words = words
        self.language = language
        pictures = []; next = nil
        fetch(0)
    }
    func again() { fetch(pictures.count == 0 ? 0 : next ?? 0) }
    func more() { if state == .ready, let next { fetch(next) } }
    func stop() { task?.cancel(); if state == .loading { state = pictures.isEmpty ? .idle : .ready } }
    private func fetch(_ from:Int) {
        guard let key = Giphy.key else { return }
        task?.cancel()
        state = .loading
        onChange?(pictures.count)
        let request = Giphy.request(words,from:from,language:language,key:key)
        task = Task { [weak self,load] in
            do {
                let page = try Giphy.read(try await load(request),from:from)
                guard let self, !Task.isCancelled else { return }
                let had = pictures.count, known = Set(pictures.map(\.id))
                pictures += page.pictures.filter { !known.contains($0.id) }
                next = page.next
                state = .ready
                at = Date()
                onChange?(had)
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError) else { return }
                // More of a list may simply not come. What is there stays.
                state = pictures.isEmpty ? .failed(error as? Giphy.Fault ?? .other) : .ready
                if !pictures.isEmpty { next = nil }
                onChange?(pictures.count)
            }
        }
    }
}
