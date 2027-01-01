import Foundation

struct LocalServer:Identifiable,Equatable,Sendable {
    struct ID:Hashable,Sendable {
        let computer:UUID, port:Int
    }
    enum State:Equatable,Sendable {
        case starting, ready, failing(Int), stopped
    }
    enum Kind:String,CaseIterable,Sendable {
        case vite, next, nuxt, react, vue, svelte, astro, angular, flask, django, fastapi, node, jupyter, python, php, rails, other

        var displayName:String {
            switch self {
            case .vite: "Vite"
            case .next: "Next.js"
            case .nuxt: "Nuxt"
            case .react: "React"
            case .vue: "Vue.js"
            case .svelte: "Svelte"
            case .astro: "Astro"
            case .angular: "Angular"
            case .flask: "Flask"
            case .django: "Django"
            case .fastapi: "FastAPI"
            case .node: "Node.js"
            case .jupyter: "Jupyter"
            case .python: "Python"
            case .php: "PHP"
            case .rails: "Ruby on Rails"
            case .other: "HTTP"
            }
        }
    }

    let computer:UUID, port:Int
    var pid:Int, program:String, scheme = "http", kind:Kind = .other, title = ""
    var state:State = .starting, since = Date(), host = "localhost"
    var id:ID { ID(computer:computer,port:port) }
    var address:URL { URL(string:"\(scheme)://\(host):\(port)/")! }

    // Only executable names count. A workspace called "django" can be running Node.
    static func commands(_ program:String) -> [String] {
        program.lowercased().split { $0.isWhitespace || $0 == "\0" }.compactMap { part in
            guard !part.hasPrefix("-"), !part.contains("=") else { return nil }
            return part.split(separator:"/").last.map { String($0).trimmingCharacters(in:CharacterSet(charactersIn:"'\"")) }
        }
    }
    static func recognise(program:String,headers:[String:String],body:String) -> Kind {
        let words = commands(program), exe = words.first ?? ""
        let names = Set(words.prefix(["env","npm","pnpm","yarn","npx","bundle"].contains(exe) ? 3 : 2))
        func has(_ tools:String...) -> Bool { !names.isDisjoint(with:tools) }
        func header(_ name:String) -> String { headers.first { $0.key.lowercased() == name }?.value.lowercased() ?? "" }
        let powered = header("x-powered-by"), server = header("server"), html = body.lowercased()
        // Rendered framework markers are more specific than the bundler or HTTP server underneath.
        if powered.contains("next.js") || html.contains("__next_data__") || html.contains("/_next/") { return .next }
        if powered.contains("nuxt") || html.contains("__nuxt") || html.contains("/_nuxt/") { return .nuxt }
        if html.contains("jupyter-config-data") || html.contains("jupyterhub-config") || html.contains("jupyterlab") { return .jupyter }
        if html.contains("astro-island") || html.contains("/_astro/") || html.contains("data-astro-") { return .astro }
        if html.contains("ng-version=") || html.contains("ng-server-context=") { return .angular }
        if html.contains("data-sveltekit") || html.contains("/_app/immutable/") || html.contains("svelte-") { return .svelte }
        if html.contains("data-v-app") || html.contains("/@id/vue") || html.contains(".vue?") { return .vue }
        if html.contains("/@react-refresh") || html.contains("react-refresh/runtime") { return .react }
        if html.contains("csrfmiddlewaretoken") || server.contains("wsgiserver") { return .django }
        if server.contains("simplehttp") { return .python }
        if powered.hasPrefix("php/") || server.hasPrefix("php ") { return .php }
        if has("next","next-server","next.js") || exe.hasPrefix("next-server(") { return .next }
        if has("nuxt","nuxi","nuxt.mjs","nuxi.mjs") { return .nuxt }
        if has("astro","astro.js","astro.mjs") { return .astro }
        if has("ng","ng.js","angular-cli") { return .angular }
        if has("svelte-kit","svelte","svelte-kit.js") { return .svelte }
        if has("vue-cli-service","vue-cli-service.js","vue") { return .vue }
        if program.contains("/react-scripts/scripts/start.js") { return .react }
        if has("react-scripts","react-scripts.js","webpack","webpack-dev-server","webpack.js") { return .react }
        if has("vite","vite.js","vite.mjs") || html.contains("/@vite/client") { return .vite }
        if has("jupyter","jupyter-lab","jupyter-notebook","jupyterlab","jupyter-server") { return .jupyter }
        if has("django-admin","django","manage.py") && words.contains("runserver") { return .django }
        if has("flask") || server.contains("werkzeug") { return .flask }
        if has("uvicorn","fastapi") || server.contains("uvicorn") { return .fastapi }
        if has("rails","rails.rb") || html.contains("data-turbo-track") && html.contains("csrf-param") { return .rails }
        if exe == "php" || exe.hasPrefix("php8") { return .php }
        if exe.hasPrefix("python") && has("http.server","simplehttpserver") { return .python }
        if powered.contains("express") || has("node","nodejs","express") { return .node }
        return .other
    }
}
