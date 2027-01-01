import SwiftUI

/// The conversation as time. Questions that came one after another stand close together, and a long silence is a long stretch
/// of line. The mark beside each question is as tall as the answer was long. Hold the line and slide to run along it.
struct TimelineSheet:View {
    struct Stop:Identifiable {
        let turn:LocalTurn, at:Date?, answer:String, weight:Int
        /// Since the stop before it. Nothing for the first one of a day.
        var gap:TimeInterval?
        var id:UUID { turn.id }
    }
    struct Day:Identifiable { let id:Date; let stops:[Stop] }
    let turns:[LocalTurn]
    @State var filter:Int
    let close:()->Void, go:(UUID)->Void
    @State private var frames:[UUID:CGRect] = [:]
    @State private var held:UUID?
    @Environment(\.accessibilityReduceMotion) private var still

    private var days:[Day] {
        let calendar = Calendar.current
        let stops = turns.indices.compactMap { index -> Stop? in
            let turn = turns[index]
            guard !turn.excerpt.isEmpty, filter == 0 ? turn.role == "user" : filter == 1 ? turn.bookmarked : !turn.files.isEmpty else { return nil }
            let answer = turn.role == "user" ? turns[(index + 1)...].prefix { $0.role != "user" }.first { !$0.content.isEmpty && $0.failed != true } : nil
            return Stop(turn:turn,at:turn.at.map { Date(timeIntervalSince1970:Double($0) / 1000) },answer:answer?.previewLine ?? "",weight:(answer ?? turn).content.count)
        }
        return Dictionary(grouping:stops) { $0.at.map(calendar.startOfDay(for:)) ?? .distantPast }.sorted { $0.key < $1.key }.map { day,list in
            var list = list
            for i in list.indices.dropFirst() { if let a = list[i - 1].at, let b = list[i].at { list[i].gap = max(0,b.timeIntervalSince(a)) } }
            return Day(id:day,stops:list)
        }
    }
    var body:some View {
        let days = days
        SheetPage(title:L10n.string("Timeline",table:.common),close:close) {
            TabsRow(titles:[words("Questions"),L10n.string("Bookmarks",table:.common),L10n.string("Files",table:.common)],index:$filter)
            if days.isEmpty {
                InkState(kind:filter == 1 ? .star : filter == 2 ? .page : .clock,title:words(filter == 1 ? "No bookmarks in this chat" : filter == 2 ? "No files in this chat" : "Nothing here yet"),
                         detail:filter == 1 ? words("Hold a message and choose Bookmark to find it here.") : "")
            }
            ForEach(days) { day in
                VStack(alignment:.leading,spacing:0) {
                    if day.id != .distantPast {
                        Text(day.id,format:.dateTime.weekday(.wide).month(.wide).day()).font(Font(TideTheme.serif(26,.regular,.title2))).padding(.bottom,18).accessibilityAddTraits(.isHeader)
                    }
                    line(day.stops)
                }.padding(.top,day.id == days.first?.id ? 4 : 16).opacity(1)
            }
        }
        .defaultScrollAnchor(.bottom,for:.initialOffset)
        .onChange(of:filter) { frames = [:]; held = nil }
    }

    private static let rail:CGFloat = 34
    private func line(_ stops:[Stop]) -> some View {
        VStack(alignment:.leading,spacing:0) {
            ForEach(stops) { stop in
                if let gap = stop.gap { silence(gap) }
                Button { TouchFeedback.shared.play(.tab); go(stop.id) } label:{ row(stop) }.buttonStyle(.plain)
                    .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action:{ frames[stop.id] = $0 }
            }
        }
        .background(alignment:.leading) { Capsule().fill(SheetKit.ink.opacity(0.13)).frame(width:2.5).padding(.leading,6.25).padding(.vertical,8) }
        .overlay(alignment:.leading) {
            Color.clear.frame(width:Self.rail).contentShape(Rectangle())
                .gesture(LongPressGesture(minimumDuration:0.14).sequenced(before:DragGesture(minimumDistance:0,coordinateSpace:.global)).onChanged { value in if case .second(true,let drag?) = value { reach(drag.location.y) } }
                    .onEnded { _ in if let held { TouchFeedback.shared.play(.confirm); go(held) } }).accessibilityHidden(true)
        }
    }
    /// The stop nearest to the finger.
    private func reach(_ y:CGFloat) {
        let near = frames.min { abs($0.value.minY + 14 - y) < abs($1.value.minY + 14 - y) }?.key
        guard near != held else { return }
        TouchFeedback.shared.play(.detent); withAnimation(still ? nil : .spring(response:0.26,dampingFraction:0.78)) { held = near }
    }
    /// The height grows with the time that passed, but slower and slower, so that a night does not fill the page.
    private func silence(_ gap:TimeInterval) -> some View {
        let minutes = gap / 60, long = minutes >= 30
        return HStack { if long { Text(String(format:words("%@ later"),Duration.seconds(gap).formatted(.units(allowed:[.hours,.minutes],width:.wide,maximumUnitCount:1)))).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.leading,Self.rail) } }
            .frame(height:min(104,12 + log2(1 + minutes) * 9)).frame(maxWidth:.infinity,alignment:.leading)
    }
    private func row(_ stop:Stop) -> some View {
        let turn = stop.turn, on = held == stop.id, tall = min(34,9 + log2(1 + Double(stop.weight) / 60) * 4.5)
        return HStack(alignment:.top,spacing:0) {
            Capsule().fill(on || turn.bookmarked ? SheetKit.tint : SheetKit.ink.opacity(0.62)).frame(width:on ? 9 : 5,height:tall)
                .background { Capsule().fill(SheetKit.paper).padding(-4) }.frame(width:15).padding(.top,5).frame(width:Self.rail,alignment:.leading)
            VStack(alignment:.leading,spacing:4) {
                HStack(alignment:.firstTextBaseline,spacing:12) {
                    Text(turn.content.isEmpty ? turn.files.map(\.name).joined(separator:", ") : String(turn.content.prefix(240))).font(.face(.body,.medium)).lineLimit(3).multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                    if let at = stop.at { Text(at,format:.dateTime.hour().minute()).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                }
                if !stop.answer.isEmpty { Text(stop.answer).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).lineLimit(on ? 4 : 2).multilineTextAlignment(.leading) }
                if !turn.files.isEmpty, !turn.content.isEmpty { ForEach(turn.files,id:\.id) { file in HStack(spacing:7) { Mark(name:file.mime.hasPrefix("image/") ? "photo" : "doc.text",size:15); Text(file.name).lineLimit(1) }.font(.face(.footnote)).foregroundStyle(SheetKit.soft) } }
            }.scaleEffect(on && !still ? 1.02 : 1,anchor:.leading).opacity(held == nil || on ? 1 : 0.4)
        }
        .foregroundStyle(SheetKit.ink).frame(maxWidth:.infinity,minHeight:44,alignment:.topLeading).contentShape(Rectangle()).accessibilityElement(children:.combine)
    }
}
