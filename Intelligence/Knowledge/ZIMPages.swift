import WebKit

/// Gives a web view the pages of a library. Nothing it shows can reach the network.
final class ZIMPages:NSObject,WKURLSchemeHandler {
    static let scheme = "zim"
    static func url(_ library:UUID,_ path:String) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = library.uuidString.lowercased(); parts.path = "/" + path
        return parts.url
    }
    private let line = DispatchQueue(label:"zim.pages",qos:.userInitiated)
    private var stopped = Set<ObjectIdentifier>()
    func webView(_ webView:WKWebView,start task:any WKURLSchemeTask) {
        guard let url = task.request.url, let id = url.host().flatMap(UUID.init(uuidString:)), let library = KnowledgeShelf.shared.library(id) else { task.didFailWithError(URLError(.badURL)); return }
        let key = ObjectIdentifier(task), path = String(url.path(percentEncoded:false).dropFirst())
        nonisolated(unsafe) let task = task
        line.async { [weak self] in
            let found = Swift.Result { () throws -> (Data,String) in
                let archive = try KnowledgeShelf.shared.archive(library)
                guard let entry = archive.article(path) else { throw URLError(.fileDoesNotExist) }
                let real = try archive.resolve(entry)
                return (try archive.content(real),archive.mime(real))
            }
            DispatchQueue.main.async {
                guard let self, self.stopped.remove(key) == nil else { return }
                switch found {
                case .success(let (data,kind)):
                    let kind = kind.isEmpty ? "application/octet-stream" : kind
                    task.didReceive(HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":kind.hasPrefix("text/") && !kind.contains("charset") ? kind + "; charset=utf-8" : kind,"Content-Length":String(data.count),"Content-Security-Policy":"default-src zim: data: 'unsafe-inline'"])!)
                    task.didReceive(data)
                    task.didFinish()
                case .failure(let error): task.didFailWithError(error)
                }
            }
        }
    }
    func webView(_ webView:WKWebView,stop task:any WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }
}
