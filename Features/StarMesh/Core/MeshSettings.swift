import Foundation

/// Each kind of use has a switch and a limit of its own.
struct MeshSettings:Codable,Equatable,Sendable {
    enum People:String,Codable,CaseIterable,Sendable { case everyone, known, verified, nobody }
    var on = false, name = ""
    var sight = MeshPolicy.Sight.everyone
    var receive = People.everyone, receipts = true, room = false
    var share = false, shareTo = People.everyone, sharePace = 0
    var relay = true, relayPace = 2_000_000, store = 64_000_000
    /// Bytes that things from others may take here.
    var space:Int64 = 20_000_000_000
    /// Below this share of the battery the device only looks after itself.
    var battery = 0.2
    var mind = People.nobody, mindMinutes = 20, mindCharging = false
    var bluetooth = true
    /// Goes on when the app is not on screen, and comes back after iOS has closed it.
    var keep = false, rouse = false, asked = false
    /// Says when something has arrived, except from the chats named here.
    var notices = true, muted:Set<String> = []
    /// Files of people one knows come by themselves up to this many bytes.
    var grab:Int64 = 25_000_000
    /// Talks to devices that run the original Bitchat, beside StarMesh and apart from it.
    var bitchat = false
    /// Seconds that letters from here may be on their way.
    var life = MeshPost.usual
    /// The internet of this device for others, and that of others for this device.
    var terms = NetTerms(), wish = NetWish()
    /// What is offered to others, by the name of its place on this device.
    var offered:Set<String> = []

    init() {}
    /// Fields that a later version adds do not lose what was chosen before.
    init(from decoder:any Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self); let d = MeshSettings()
        func get<T:Decodable>(_ key:CodingKeys,_ other:T) -> T { (try? c.decodeIfPresent(T.self,forKey:key)) ?? other }
        on = get(.on,d.on); name = get(.name,d.name); sight = get(.sight,d.sight); receive = get(.receive,d.receive); receipts = get(.receipts,d.receipts); room = get(.room,d.room)
        share = get(.share,d.share); shareTo = get(.shareTo,d.shareTo); sharePace = get(.sharePace,d.sharePace); relay = get(.relay,d.relay); relayPace = get(.relayPace,d.relayPace); store = get(.store,d.store)
        space = get(.space,d.space); battery = get(.battery,d.battery); mind = get(.mind,d.mind); mindMinutes = get(.mindMinutes,d.mindMinutes); mindCharging = get(.mindCharging,d.mindCharging)
        keep = get(.keep,d.keep); rouse = get(.rouse,d.rouse); asked = get(.asked,d.asked); notices = get(.notices,d.notices); muted = get(.muted,d.muted); grab = get(.grab,d.grab)
        bluetooth = get(.bluetooth,d.bluetooth); offered = get(.offered,d.offered); bitchat = get(.bitchat,d.bitchat); terms = get(.terms,d.terms); wish = get(.wish,d.wish); life = get(.life,d.life)
    }
}
/// What the device can spare right now.
struct MeshEnergy:Equatable,Sendable {
    var level = 1.0, charging = true, saving = false, hot = false
    enum Rest:String,Sendable { case battery, saving, heat }
    func rest(_ settings:MeshSettings) -> Rest? { hot ? .heat : charging ? nil : saving ? .saving : level < settings.battery ? .battery : nil }
}
