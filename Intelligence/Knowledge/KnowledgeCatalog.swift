import Foundation

/// The public list of libraries kept by Kiwix. Only the words of a search are sent.
enum KnowledgeCatalog {
    struct Item:Identifiable,Equatable,Sendable,Codable {
        var id = ""
        var title = "", about = "", language = "", name = "", flavour = "", category = "", creator = ""
        var edition = ""
        var articles = 0
        var bytes:Int64 = 0
        var file:URL?
        var picture:URL?
        var pictures = true
        var uuid:UUID? { UUID(uuidString:id) }
    }
    static let base = URL(string:"https://opds.library.kiwix.org")!
    static let categories = ["wikipedia","wiktionary","wikivoyage","wikibooks","wikiversity","wikiquote","wikisource","gutenberg","stack_exchange","ifixit","ted","phet","other"]

    static func find(_ words:String = "",language:String = "",category:String = "",from:Int = 0,most:Int = 40) async throws -> (items:[Item],total:Int) {
        var url = URLComponents(url:base.appending(path:"catalog/v2/entries"),resolvingAgainstBaseURL:false)!
        url.queryItems = [("q",words),("lang",language),("category",category),("start",String(from)),("count",String(most))].filter { !$0.1.isEmpty }.map { URLQueryItem(name:$0.0,value:$0.1) }
        var request = URLRequest(url:url.url!,timeoutInterval:20)
        request.setValue("application/atom+xml",forHTTPHeaderField:"Accept")
        let (data,response) = try await URLSession.guarded.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let reader = Reader()
        let parser = XMLParser(data:data)
        parser.delegate = reader
        guard parser.parse() else { throw URLError(.cannotParseResponse) }
        return (reader.items.filter { $0.file != nil && $0.uuid != nil },reader.total)
    }
    private final class Reader:NSObject,XMLParserDelegate {
        var items:[Item] = [], total = 0
        private var item:Item?, text = "", people = false
        func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String] = [:]) {
            text = ""
            switch name {
            case "entry": item = Item()
            case "author","publisher": people = true
            case "link":
                guard let href = attributes["href"], let url = URL(string:href,relativeTo:KnowledgeCatalog.base)?.absoluteURL else { return }
                if attributes["type"] == "application/x-zim" {
                    let plain = href.hasSuffix(".meta4") ? URL(string:String(href.dropLast(6))) : url
                    // Only from the people who make them, and only safely.
                    guard let plain, plain.scheme == "https", plain.host()?.hasSuffix("kiwix.org") == true || plain.host()?.hasSuffix("openzim.org") == true else { return }
                    item?.file = plain; item?.bytes = Int64(attributes["length"] ?? "") ?? 0
                } else if attributes["rel"]?.contains("thumbnail") == true { item?.picture = url }
            default: break
            }
        }
        func parser(_ parser:XMLParser,foundCharacters string:String) { text += string }
        func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
            let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
            switch name {
            case "entry": if let item { items.append(item) }; item = nil
            case "totalResults": total = Int(value) ?? 0
            case "author": people = false
            case "publisher": people = false
            case "id": item?.id = value.replacingOccurrences(of:"urn:uuid:",with:"").uppercased()
            case "title": item?.title = value
            case "summary": item?.about = value
            case "language": item?.language = value
            case "flavour": item?.flavour = value
            case "category": item?.category = value
            case "tags": item?.pictures = !value.contains("_pictures:no")
            case "articleCount": item?.articles = Int(value) ?? 0
            case "issued","dc:issued": item?.edition = String(value.prefix(10))
            case "updated": if item?.edition.isEmpty == true { item?.edition = String(value.prefix(10)) }
            case "name": if people { if item?.creator.isEmpty == true { item?.creator = value } } else { item?.name = value }
            default: break
            }
            text = ""
        }
    }
}
