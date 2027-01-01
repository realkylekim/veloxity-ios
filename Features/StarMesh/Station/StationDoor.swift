import Foundation
import Network
import UIKit

/// iOS only takes a configuration profile from Safari, Mail or Files. This hands it to Safari from the device itself: a
/// door that answers one address on this device alone, for a minute.
@MainActor enum StationDoor {
    private static var open:NWListener?
    static func hand(_ data:Data) async -> Bool {
        open?.cancel()
        let how = NWParameters.tcp; how.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        guard let door = try? NWListener(using:how) else { return false }
        open = door; let path = "/" + MeshCode.random(16).hex + ".mobileconfig"
        door.newConnectionHandler = { line in
            line.start(queue:.global(qos:.userInitiated))
            line.receive(minimumIncompleteLength:1,maximumLength:8192) { asked,_,_,_ in
                let fine = asked.map { String(decoding:$0,as:UTF8.self).hasPrefix("GET " + path + " ") } ?? false
                let head = fine ? "HTTP/1.1 200 OK\r\nContent-Type: application/x-apple-aspen-config\r\nContent-Disposition: attachment; filename=\"station.mobileconfig\"\r\nCache-Control: no-store\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n" : "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                line.send(content:Data(head.utf8) + (fine ? data : Data()),contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { _ in line.cancel() })
            }
        }
        let port:UInt16? = await withCheckedContinuation { next in
            nonisolated(unsafe) var told = false
            door.stateUpdateHandler = { state in switch state { case .ready: if !told { told = true; next.resume(returning:door.port?.rawValue) }; case .failed,.cancelled: if !told { told = true; next.resume(returning:nil) }; default: break } }
            door.start(queue:.main)
        }
        guard let port, let url = URL(string:"http://127.0.0.1:\(port)\(path)") else { door.cancel(); return false }
        // Safari comes to the front, and this app has to go on answering until it has the file.
        var job = UIBackgroundTaskIdentifier.invalid; let end = { door.cancel(); if job != .invalid { UIApplication.shared.endBackgroundTask(job); job = .invalid } }
        job = UIApplication.shared.beginBackgroundTask(withName:"station.profile") { end() }
        let went = await UIApplication.shared.open(url)
        Task { try? await Task.sleep(for:.seconds(went ? 25 : 0)); end() }
        return went
    }
}

/// What the app brings along for boards: the tool for a computer, the source of the firmware, and the firmware itself.
@MainActor enum StationKit {
    static let folder = Bundle.main.url(forResource:"StationKit",withExtension:nil)
    private static var read:[String:StationFirmware] = [:]
    static func firmware(_ chip:String) -> StationFirmware? {
        if let one = read[chip] { return one }
        guard let folder, let all = try? FileManager.default.contentsOfDirectory(at:folder.appending(path:"build"),includingPropertiesForKeys:nil), let file = all.first(where:{ $0.lastPathComponent.hasPrefix("starmesh-station-\(chip)-") && $0.pathExtension == "smfw" }),
              let made = (try? Data(contentsOf:file)).flatMap(StationFirmware.init), made.chip == chip else { return nil }
        read[chip] = made; return made
    }
    /// All of it in one file, for AirDrop or Files.
    static func pack() async -> URL? {
        guard let folder else { return nil }
        return await Task.detached {
            var trouble:NSError?, made:URL?
            NSFileCoordinator().coordinate(readingItemAt:folder,options:.forUploading,error:&trouble) { zip in let to = FileManager.default.temporaryDirectory.appending(path:"StarMesh Station.zip"); try? FileManager.default.removeItem(at:to); if (try? FileManager.default.copyItem(at:zip,to:to)) != nil { made = to } }
            return made
        }.value
    }
}
