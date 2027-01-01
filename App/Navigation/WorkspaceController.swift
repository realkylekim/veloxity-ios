import UIKit

enum WorkspaceDestination:Hashable {
    case studio, projects, scheduled, character, workspace, history, rail, files, agents, settings, plugins, prompts, starmesh, newChat, settingsPanel(String), starter(String), thread(String), draft(String)
}

enum Service {
    static func accountID(_ account:Object) -> String? {
        guard let id = account["id"] as? String, !id.isEmpty,
              !["REVIEW","SUSPENDED","FROZEN"].contains(account["status"] as? String ?? "") else { return nil }
        return id
    }
    static func chatURL(environment: [String:String]) -> URL {
        #if DEBUG
        let production = environment["VELOXITY_PRODUCTION"]?.lowercased()
        if production != "true" && production != "1" {
            let port = environment["VELOXITY_LOCAL_PORT"].flatMap(UInt16.init) ?? 3003
            return URL(string: "http://localhost:\(port == 0 ? 3003 : port)")!
        }
        #endif
        return URL(string: "https://chat.veloxity.si")!
    }

    #if DEBUG
    static let chat = chatURL(environment: ProcessInfo.processInfo.environment)
    static let dash = chat.host == "localhost" ? URL(string: "http://localhost:3001")! : productionDash
    #else
    static let chat = chatURL(environment: [:])
    static let dash = productionDash
    #endif
    private static let productionDash = URL(string: "https://dash.veloxity.si")!
}

extension GlassInput {
    func connectFiles(_ archive:ChatArchive,receive:((DraftFile)->Void)?,error:@escaping (String)->Void) {
        do {
            let index = try LibraryIndex.load(in:archive)
            let items = index.files(in:archive.threads).map(\.file)
            commandFiles = items.map(\.name)
            onCommandFile = { name in
                guard let file = items.first(where:{$0.name == name}) else { return }
                do {
                    let bytes = try Data(contentsOf:archive.folder.appendingPathComponent(file.id.uuidString),options:.mappedIfSafe)
                    receive?(DraftFile(name:file.name,mime:file.mime,bytes:bytes))
                } catch let issue { error(issue.localizedDescription) }
            }
        } catch let issue { error(issue.localizedDescription) }
    }
}
