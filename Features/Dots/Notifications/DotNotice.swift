import Intents
import UIKit
import UserNotifications

/// Dot writes to you the way a person does: its own face where the app icon
/// would be, and what it said. Nothing here leaves the device.
enum DeviceDotNotice {
    static let prefix = "dot.local.reply."
    static let category = "dot.reply"
    static var enabled:Bool {
        get { UserDefaults.standard.bool(forKey:"dot.local.notices") }
        set {
            UserDefaults.standard.set(newValue,forKey:"dot.local.notices")
            if !newValue {
                let center = UNUserNotificationCenter.current()
                Task {
                    let ids = await center.deliveredNotifications().map { $0.request.identifier }.filter { $0.hasPrefix(prefix) }
                    center.removeDeliveredNotifications(withIdentifiers:ids)
                }
            }
        }
    }
    static func eligible(_ thread:LocalThread) -> Bool {
        guard thread.bot == true,thread.locked != true,thread.deleted == nil,thread.archived != true,
              let last = thread.turns.last,last.role == "assistant",last.deviceOnly == true,
              last.failed != true,!last.content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        return true
    }

    /// With previews turned off, iOS shows this line and not the reply.
    static var reply:UNNotificationCategory {
        UNNotificationCategory(identifier:category,actions:[],intentIdentifiers:[],
                               hiddenPreviewsBodyPlaceholder:L10n.string("Your Dot reply is ready.", table: .common),options:[])
    }

    /// The words of a reply, without the marks that only format it.
    static func preview(_ source:String) -> String {
        var text = source.replacingOccurrences(of:#"(?s)<think>.*?(</think>|\z)"#,with:"",options:.regularExpression)
        text = text.replacingOccurrences(of:#"(?m)^\s*(```|~~~).*$"#,with:"",options:.regularExpression)
        text = text.replacingOccurrences(of:#"(?m)^\s{0,3}(#{1,6}|>+)\s+"#,with:"",options:.regularExpression)
        text = text.replacingOccurrences(of:#"(?m)^(\s*)[-*+]\s+"#,with:"$1• ",options:.regularExpression)
        text = text.replacingOccurrences(of:#"(?m)^\s*([-*_]\s*){3,}$"#,with:"",options:.regularExpression)
        if let plain = try? AttributedString(markdown:text,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace)) {
            text = String(plain.characters)
        }
        text = text.replacingOccurrences(of:#"\s*\n\s*"#,with:"\n",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        return text.count > 600 ? String(text.prefix(600)).trimmingCharacters(in:.whitespacesAndNewlines)+"…" : text
    }

    /// iOS crops the sender's picture to a circle, so Dot gets a backdrop and room.
    @MainActor static func portrait(_ profile:BotProfile) -> Data? {
        let side:CGFloat = 180
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let (r,g,b) = (profile.tint ?? profile.character.tint).pigment(for:profile.character)
        func shade(_ amount:CGFloat) -> CGColor {
            UIColor(red:CGFloat(r)/255*amount,green:CGFloat(g)/255*amount,blue:CGFloat(b)/255*amount,alpha:1).cgColor
        }
        return UIGraphicsImageRenderer(size:CGSize(width:side,height:side),format:format).image { context in
            if let light = CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB),colors:[shade(0.34),shade(0.1)] as CFArray,locations:[0,1]) {
                context.cgContext.drawRadialGradient(light,startCenter:CGPoint(x:side/2,y:side*0.36),startRadius:0,
                    endCenter:CGPoint(x:side/2,y:side/2),endRadius:side*0.72,options:.drawsAfterEndLocation)
            }
            let size = side*0.8
            profile.avatar(size:size).draw(in:CGRect(x:(side-size)/2,y:(side-size)/2+side*0.02,width:size,height:size))
        }.pngData()
    }

    @MainActor static func content(_ reply:String,from profile:BotProfile = .current) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = profile.name
        let words = preview(reply)
        content.body = words.isEmpty ? L10n.string("Your Dot reply is ready.", table: .common) : words
        content.sound = .default
        content.interruptionLevel = .active
        content.categoryIdentifier = category
        content.threadIdentifier = "dot"
        let picture = portrait(profile).map { INImage(imageData:$0) }
        let dot = INPerson(personHandle:INPersonHandle(value:"dot",type:.unknown),nameComponents:nil,displayName:profile.name,
                           image:picture,contactIdentifier:nil,customIdentifier:"dot")
        let message = INSendMessageIntent(recipients:nil,outgoingMessageType:.outgoingMessageText,content:content.body,
                                          speakableGroupName:nil,conversationIdentifier:"dot",serviceName:nil,sender:dot,attachments:nil)
        return (try? content.updating(from:message)) ?? content
    }

    @MainActor static func post(_ thread:LocalThread) {
        guard enabled,eligible(thread),let last = thread.turns.last else { return }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:prefix+last.id.uuidString,content:content(last.content),trigger:nil),withCompletionHandler:nil)
    }
}
