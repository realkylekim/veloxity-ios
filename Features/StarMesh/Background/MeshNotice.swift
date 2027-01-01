import Intents
import UIKit
import UserNotifications

/// What arrives over StarMesh, told the way messages are: with who wrote it, and with room for an answer right there.
/// All of it is made on this device. No server knows that there was anything to tell.
@MainActor enum MeshNotice {
    nonisolated static let prefix = "starmesh.word."
    private nonisolated static let talk = "starmesh.talk", door = "starmesh.door"
    private enum Act { nonisolated static let answer = "answer", seen = "seen" }

    static var categories:[UNNotificationCategory] {
        [UNNotificationCategory(identifier:talk,actions:[
            UNTextInputNotificationAction(identifier:Act.answer,title:meshText("Reply"),options:[.authenticationRequired],textInputButtonTitle:meshText("Send"),textInputPlaceholder:meshText("Message")),
            UNNotificationAction(identifier:Act.seen,title:meshText("Mark as seen"),options:[.authenticationRequired])
         ],intentIdentifiers:[],hiddenPreviewsBodyPlaceholder:meshText("A message over StarMesh"),options:[.allowInCarPlay]),
         UNNotificationCategory(identifier:door,actions:[],intentIdentifiers:[],options:[])]
    }
    /// iOS asks once, when there is a reason to.
    static func ask() { Task { let center = UNUserNotificationCenter.current(); if await center.notificationSettings().authorizationStatus == .notDetermined { _ = try? await center.requestAuthorization(options:[.alert,.sound,.badge]) } } }

    static func word(_ hub:MeshHub,_ chat:MeshChat,_ entry:MeshEntry) {
        guard hub.settings.notices, !hub.settings.muted.contains(chat.id) else { return }
        // Nobody chooses what a stranger puts on the Lock Screen, and one knock is enough.
        if chat.request {
            let words = UNMutableNotificationContent()
            words.title = "StarMesh"; words.body = meshText("Someone new wants to write to you."); words.sound = .default
            words.categoryIdentifier = door; words.threadIdentifier = prefix + chat.id; words.userInfo = ["chat":chat.id]
            post(words,chat.id + "/door")
        } else { say(hub,chat,entry,MeshNames.line(entry)) }
        badge(hub)
    }
    /// Someone asks about a station, answers, or sends an invitation.
    static func station(_ hub:MeshHub,_ title:String,_ text:String,_ id:String) {
        guard hub.settings.notices, UIApplication.shared.applicationState != .active else { return }
        let words = UNMutableNotificationContent(); words.title = title; words.body = text; words.sound = .default; words.categoryIdentifier = door; words.threadIdentifier = prefix + "stations"; post(words,"station/" + id)
    }
    static func file(_ hub:MeshHub,_ chat:MeshChat,_ entry:MeshEntry) {
        guard hub.settings.notices, !hub.settings.muted.contains(chat.id), !chat.request, let piece = entry.note.piece else { return }
        say(hub,chat,entry,meshText("%@ is here.",piece.name),"/file")
    }
    private static func say(_ hub:MeshHub,_ chat:MeshChat,_ entry:MeshEntry,_ text:String,_ kind:String = "") {
        let words = UNMutableNotificationContent(), who = entry.note.dot?.name ?? entry.author.flatMap { hub.people[$0]?.title } ?? entry.name, from = entry.author ?? ""
        words.title = who; words.body = text; words.sound = .default
        words.categoryIdentifier = talk; words.threadIdentifier = prefix + chat.id; words.userInfo = ["chat":chat.id]
        if entry.note.piece?.kind == .photo, let file = entry.file, let picture = copy(hub.archive.files.appending(path:file)) { words.attachments = [picture] }
        func person(_ id:String,_ name:String,me:Bool = false) -> INPerson { INPerson(personHandle:INPersonHandle(value:id,type:.unknown),nameComponents:nil,displayName:name,image:me ? nil : INImage(imageData:face(name,id)),contactIdentifier:nil,customIdentifier:id,isMe:me) }
        let sender = person(from,who), group = chat.circle.map { INSpeakableString(spokenPhrase:$0.name) }
        // Two or more who get it make it a group for iOS.
        let others = chat.circle?.members.filter { $0.card.id != from }.prefix(4).map { person($0.card.id,$0.card.name,me:$0.card.id == hub.me) }
        let message = INSendMessageIntent(recipients:others,outgoingMessageType:.outgoingMessageText,content:text,speakableGroupName:group,conversationIdentifier:chat.id,serviceName:nil,sender:sender,attachments:nil)
        if let circle = chat.circle { words.subtitle = circle.name; message.setImage(INImage(imageData:face(circle.name,circle.id)),forParameterNamed:\.speakableGroupName) }
        post((try? words.updating(from:message)) ?? words,chat.id + "/" + entry.id + kind)
    }
    private static func post(_ words:UNNotificationContent,_ name:String) { UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:prefix + name,content:words,trigger:nil)) }
    /// iOS takes the file it is given, so it gets one of its own.
    private static func copy(_ url:URL) -> UNNotificationAttachment? {
        let to = FileManager.default.temporaryDirectory.appending(path:"notice-" + url.lastPathComponent); try? FileManager.default.removeItem(at:to)
        guard (try? FileManager.default.copyItem(at:url,to:to)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier:"picture",url:to)
    }
    /// The first letter on the metal of their card, in its colour.
    static func face(_ name:String,_ id:String) -> Data {
        let side:CGFloat = 160, tint = CardColours.tint(id), format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size:.init(width:side,height:side),format:format).pngData { page in
            UIColor(white:0.86,alpha:1).setFill(); page.fill(CGRect(x:0,y:0,width:side,height:side))
            if let light = CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB),colors:[tint.withAlphaComponent(0.95).cgColor,tint.withAlphaComponent(0.25).cgColor] as CFArray,locations:[0,1]) {
                page.cgContext.drawRadialGradient(light,startCenter:.init(x:side * 0.24,y:side * 0.2),startRadius:0,endCenter:.init(x:side * 0.4,y:side * 0.4),endRadius:side * 0.9,options:.drawsAfterEndLocation)
            }
            let letter = String(name.trimmingCharacters(in:.whitespacesAndNewlines).first.map(String.init) ?? "").uppercased() as NSString, ink:[NSAttributedString.Key:Any] = [.font:UIFont.face(ofSize:78,weight:.medium),.foregroundColor:UIColor(white:0.16,alpha:1)], size = letter.size(withAttributes:ink)
            letter.draw(at:.init(x:(side - size.width) / 2,y:(side - size.height) / 2),withAttributes:ink)
        }
    }

    /// Once a conversation was looked at, nothing about it is left on the Lock Screen.
    static func clear(_ chat:String) {
        let center = UNUserNotificationCenter.current()
        Task { center.removeDeliveredNotifications(withIdentifiers:await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix + chat + "/") }) }
    }
    static func badge(_ hub:MeshHub) {
        let count = hub.settings.notices ? hub.chats.values.reduce(0) { $0 + (hub.settings.muted.contains($1.id) ? 0 : $1.unread) } : 0
        Task { try? await UNUserNotificationCenter.current().setBadgeCount(count) }
    }

    /// An answer goes the same way as one that is written in the app. If iOS stops the app first, it stays in the chat and leaves when the app runs again.
    static func act(_ action:String,_ text:String?,_ chat:String) async {
        guard !chat.isEmpty else { return }
        switch action {
        case Act.answer:
            guard let text = text?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty else { return }
            let hub = StarMesh.shared.hub
            var job = UIBackgroundTaskIdentifier.invalid
            let end = { if job != .invalid { UIApplication.shared.endBackgroundTask(job); job = .invalid } }
            job = UIApplication.shared.beginBackgroundTask(withName:"starmesh.answer") { end() }
            hub.see(chat,away:true); try? hub.say(text,in:chat)
            let mine = hub.chats[chat]?.entries.last?.id
            for _ in 0..<20 { if hub.chats[chat]?.entries.first(where:{ $0.id == mine })?.delivered.isEmpty == false { break }; try? await Task.sleep(for:.milliseconds(400)) }
            end()
        case Act.seen: StarMesh.shared.hub.see(chat,away:true)
        case UNNotificationDefaultActionIdentifier: SceneDelegate.follow(.mesh(chat))
        default: break
        }
    }
}
