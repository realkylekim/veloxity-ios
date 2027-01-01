import CoreLocation
import Foundation
import MapKit

extension PersonalTools {
    static let people = AgentTool(name:"people",about:"Look up someone in the person's contacts, or list birthdays and other dates coming up.",fields:[
        .init("name",.text,"a name or a relation such as mother"),.init("days",.number,"list dates within this many days")
    ],source:"contacts",progress:say("Checking your contacts")) { input in
        let source = ContactSource()
        if let name = input["name"] {
            var found = try await source.people(matching:name)
            if found.isEmpty { found = try await source.people().filter { person in person.nickname.localizedStandardContains(name) || person.relations.contains { $0.localizedStandardContains(name) } } }
            return AgentOutcome(text:found.isEmpty ? "No contact matches." : found.prefix(6).map { person in
                ([person.name,person.nickname,person.company] + person.phones.prefix(3) + person.mails.prefix(3) + person.relations + person.dates.compactMap { date in person.next(date.date).map { date.name + ": next " + AgentClock.text($0,day:true) } } + [person.address]).filter { !$0.isEmpty }.joined(separator:" | ")
            }.joined(separator:"\n"),count:min(6,found.count))
        }
        let limit = Date().addingTimeInterval((input.number("days") ?? 30) * 86400)
        let dates = try await source.people().flatMap { person in person.dates.compactMap { date in person.next(date.date).map { (person.name,date.name,$0) } } }.filter { $0.2 <= limit }.sorted { $0.2 < $1.2 }
        return AgentOutcome(text:dates.isEmpty ? "No dates coming up." : dates.prefix(40).map { "\($0.0) | \($0.1) | \(AgentClock.text($0.2,day:true))" }.joined(separator:"\n"),count:min(40,dates.count))
    }

    static let health = AgentTool(name:"health",about:"Read sleep, activity, heart and workout records with their trend. Describe them plainly. It is not a diagnosis.",fields:[
        .init("measures",.texts,"any of " + HealthSource.Measure.allCases.map(\.rawValue).joined(separator:", "),needed:true),.init("days",.number,"how many days back, up to 120")
    ],source:"health",progress:say("Reading your health records")) { input in
        let source = HealthSource(), count = Int(input.number("days") ?? 14)
        var parts:[String] = [], total = 0
        for measure in input.texts("measures").compactMap({ HealthSource.Measure(rawValue:$0.lowercased()) }).prefix(5) {
            if measure == .workouts {
                let list = try await source.workouts(count)
                parts.append("workouts:\n" + (list.isEmpty ? "none" : list.joined(separator:"\n"))); total += list.count
            } else {
                let days = try await source.days(measure,count)
                parts.append(HealthSource.report(measure,days)); total += days.count
            }
        }
        guard !parts.isEmpty else { throw AgentProblem("Name at least one measure.") }
        return AgentOutcome(text:parts.joined(separator:"\n"),count:total)
    }

    static let whereNow = AgentTool(name:"where_now",about:"The person's present place: address and coordinates.",fields:[],source:"location",progress:say("Finding where you are")) { _ in
        let place = try await PlaceSource.Locator.shared.here()
        let name = try? await CLGeocoder().reverseGeocodeLocation(place).first
        let words = [name?.name,name?.subLocality,name?.locality,name?.administrativeArea,name?.country].compactMap { $0 }
        return AgentOutcome(text:(words.reduce(into:[]) { if !$0.contains($1) { $0.append($1) } }).joined(separator:", ") + String(format:" (%.4f, %.4f, within %.0f m)",place.coordinate.latitude,place.coordinate.longitude,place.horizontalAccuracy),count:1)
    }
    static let movement = AgentTool(name:"movement",about:"Whether the person is walking, driving or still, and steps since a time.",fields:[.init("since",.text,"start time, at most seven days ago")],source:"motion",progress:say("Checking how you are moving")) { input in
        let source = MotionSource(), from = max(input.date("since") ?? Calendar.current.startOfDay(for:Date()),Date().addingTimeInterval(-7 * 86400))
        var parts:[String] = []
        if let now = try? await source.moving() { parts.append("Now " + now) }
        let walked = try await source.walked(from)
        parts.append("\(walked.steps) steps, \(Int(walked.metres)) m since " + AgentClock.text(from))
        return AgentOutcome(text:parts.joined(separator:"\n"),count:1)
    }

    static func weather(_ open:Set<PersonalSource>) -> AgentTool {
        AgentTool(name:"weather",about:"Forecast for a place and time, up to about ten days ahead.",fields:[
            .init("place",.text,open.contains(.location) ? "leave out for here" : "a city or address",needed:!open.contains(.location)),.init("from",.text,"start"),.init("to",.text,"end")
        ],source:"weather",progress:say("Checking the weather")) { input in
            let from = input.date("from") ?? Date(), to = end(input,"to") ?? from.addingTimeInterval(86400), spot:CLLocation
            if let name = input["place"] {
                guard let found = try await CLGeocoder().geocodeAddressString(name).first?.location else { throw AgentProblem("That place was not found.") }
                spot = found
            } else if PersonalSettings.load().chosen(.location) != .disabled { spot = try await PlaceSource.Locator.shared.here() } else { throw AgentProblem("Name a place.") }
            return AgentOutcome(text:WeatherSource.report(try await WeatherSource.hours(spot,from:from,to:min(to,from.addingTimeInterval(10 * 86400)))),count:input["place"] == nil ? 1 : 0)
        }
    }

    @MainActor private static func point(_ name:String?,_ open:Set<PersonalSource>) async throws -> MKMapItem {
        guard let name, !name.isEmpty, name.lowercased() != "here" else {
            guard open.contains(.location), PersonalSettings.load().chosen(.location) != .disabled else { throw AgentProblem("Location is off, so say where to start from.") }
            return try await MapSource.here()
        }
        guard let item = try await MapSource.find(name,limit:1).first else { throw AgentProblem("\(name) was not found.") }
        return item
    }
    static func route(_ open:Set<PersonalSource>) -> AgentTool {
        AgentTool(name:"route",about:"Real travel time between two places and when to leave. Set open to start directions in Maps, only when the person wants to go now.",fields:[
            .init("to",.text,"destination",needed:true),.init("from",.text,"start, leave out for here"),.init("way",.choice(MapSource.Way.allCases.map(\.rawValue)),"how"),
            .init("arrive",.text,"be there by"),.init("leave",.text,"leave at"),.init("open",.flag,"start directions")
        ],source:"maps",progress:say("Working out the way")) { input in
            let to = try await point(input["to"],open), way = MapSource.Way(rawValue:input["way"] ?? "") ?? .drive
            if input.flag("open") {
                let opened = await MainActor.run { to.openInMaps(launchOptions:[MKLaunchOptionsDirectionsModeKey:way.launch]) }
                guard opened else { throw AgentProblem("Maps did not open.") }
                return AgentOutcome(text:"Directions to \(to.name ?? "") are open in Maps.")
            }
            let from = try await point(input["from"],open)
            let trip = try await MapSource.trip(from:from,to:to,way:way,leave:input.date("leave"),arrive:input.date("arrive"))
            return AgentOutcome(text:"\(way.rawValue) to \(to.name ?? input["to"]!): \(trip.minutes) min" + (trip.kilometres.map { String(format:", %.1f km",$0) } ?? "") + ". Leave " + AgentClock.text(trip.leave) + ", arrive " + AgentClock.text(trip.arrive),count:input["from"] == nil ? 1 : 0)
        }
    }
    static func places(_ open:Set<PersonalSource>) -> AgentTool {
        AgentTool(name:"places",about:"Find places such as cafes, sights or hotels near here or near a named place.",fields:[
            .init("query",.text,"what kind or name",needed:true),.init("near",.text,"leave out for here")
        ],source:"maps",progress:say("Looking for places")) { input in
            let centre = try await point(input["near"],open)
            let found = try await MapSource.find(input["query"] ?? "",near:centre.placemark.coordinate,limit:8)
            let origin = CLLocation(latitude:centre.placemark.coordinate.latitude,longitude:centre.placemark.coordinate.longitude)
            return AgentOutcome(text:found.isEmpty ? "None found." : found.map { item in
                let away = item.placemark.location.map { Int($0.distance(from:origin)) } ?? 0
                return [item.name,item.placemark.title,"\(away) m away",item.phoneNumber].compactMap { $0 }.joined(separator:" | ")
            }.joined(separator:"\n"),count:input["near"] == nil ? 1 : 0)
        }
    }

    static let music = AgentTool(name:"music",about:"See what the person listens to, or play or pause Apple Music.",fields:[
        .init("action",.choice(["library","play","pause"]),"what to do",needed:true),.init("query",.text,"a song, artist, album, playlist or mood")
    ],source:"music",progress:say("Opening your music"),risk:{ $0["action"] == "library" ? .read : .low },preview:{ input in
        input["action"] == "pause" ? AgentPreview(title:say("Pause the music"),lines:[],confirm:say("Pause"),done:say("Music paused")) : input["query"].map { AgentPreview(title:say("Play music"),lines:[.init(icon:"waveform",text:$0)],confirm:say("Play"),done:say("Playing music")) }
    }) { input in
        guard await MusicSource().grant().usable else { throw AgentProblem.closed("music") }
        switch input["action"] {
        case "play": return AgentOutcome(text:try await MusicSource.play(input["query"] ?? ""))
        case "pause": MusicSource.pause(); return AgentOutcome(text:"Paused.")
        default: return AgentOutcome(text:try await MusicSource.library(),count:1)
        }
    }

    static let home = AgentTool(name:"home",about:"See lights, switches, fans, blinds and thermostats, or change one. Locks, doors, alarms and cameras are not available.",fields:[
        .init("action",.choice(["list","set"]),"what to do",needed:true),.init("name",.text,"device or room"),.init("room",.text,"room"),.init("on",.flag,"on or off"),.init("level",.number,"brightness, position or degrees Celsius")
    ],source:"home",progress:say("Checking your home"),risk:{ $0["action"] == "set" ? .low : .read },preview:{ input in
        let names = await HomeSource.House.shared.names(input["name"] ?? "",input["room"])
        guard input["action"] == "set", !names.isEmpty, input.raw["on"] != nil || input.number("level") != nil else { return nil }
        let state = [input.raw["on"] == nil ? nil : input.flag("on") ? say("On") : say("Off"),input.number("level").map { $0.formatted() }].compactMap { $0 }.joined(separator:", ")
        return AgentPreview(title:say("Change at home"),lines:names.prefix(12).map { .init(icon:"house",text:$0,detail:state) },confirm:say("Change"),done:say("Changed at home"))
    }) { input in
        if input["action"] == "set" {
            return AgentOutcome(text:try await HomeSource.House.shared.set(input["name"] ?? "",input["room"],on:input.raw["on"] == nil ? nil : input.flag("on"),level:input.number("level")))
        }
        return AgentOutcome(text:try await HomeSource.House.shared.list(),count:1)
    }
}
