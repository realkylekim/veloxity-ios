#if DEBUG
import SwiftUI
import UIKit

/// Every control of the kit in every state it can have, on one page. Launch the app with DOT_GALLERY=1 to see it; the snapshot
/// tests draw the same sections. The words are samples and never reach a person, so they are not translated.
struct KitGallery:View {
    enum Part:String,CaseIterable { case buttons, choices, numbers, places, wells }
    var parts = Part.allCases
    @State private var on = true
    @State private var tab = 0
    @State private var number = 0.4
    @State private var count = 3.0
    @State private var picked = 1
    @State private var day = Date(timeIntervalSince1970:1_767_225_600)
    @State private var color = UIColor.systemTeal
    @State private var words = "Notes.txt"
    var body:some View {
        VStack(alignment:.leading,spacing:26) { ForEach(parts,id:\.self) { part in VStack(alignment:.leading,spacing:12) { Text(part.rawValue.capitalized).font(.face(.headline)); view(part) } } }
            .padding(20).frame(maxWidth:.infinity,alignment:.leading).background(SheetKit.paper).foregroundStyle(SheetKit.ink)
    }
    @ViewBuilder private func view(_ part:Part) -> some View {
        switch part {
        case .buttons:
            ForEach([true,false],id:\.self) { on in HStack(spacing:10) { ForEach([KitPressing.Look.soft,.main,.danger,.plain],id:\.self) { look in Button { } label:{ Text("Save").font(.face(.headline)).padding(.horizontal,18).frame(minHeight:44) }.buttonStyle(KitPressing(look:look)) } }.disabled(!on) }
        case .choices:
            HStack(spacing:18) { KitToggle(on:on) { on = $0 }; KitToggle(on:!on) { on = !$0 }; KitCheck(value:.off); KitCheck(value:.on); KitCheck(value:.some); KitRadio(on:false); KitRadio(on:true) }
            KitDropdown(options:["Small","Regular","Large"],chosen:picked,shown:["Small","Regular","Large"][picked],name:"Size") { picked = $0 }
            KitTabs(titles:["Document one","Second","A third with a long name"],chosen:tab,pick:{ tab = $0 },close:{ _ in })
            KitTabs(titles:["Day","Week","Month"],chosen:tab,pick:{ tab = $0 },full:true)
        case .numbers:
            KitSlider(value:number,range:0...1,step:nil,digits:2,name:"Volume") { number = $0 }
            KitStepper(value:count,range:0...10,step:1,digits:0,name:"Copies") { count = $0 }
            KitProgress(share:0.62)
        case .places:
            KitCrumbs(parts:["Home","Projects","Website","Pictures"].enumerated().map { .init(id:$0,title:$1,icon:$0 == 0 ? "house" : nil,go:{}) })
            HStack(spacing:12) { KitDate(date:day,name:"Day") { day = $0 }; KitColor(color:color,name:"Colour") { color = $0 } }
        case .wells:
            TextField("Name",text:$words).font(.face(.body)).padding(.horizontal,16).frame(minHeight:48).modifier(KitWell(round:24))
            TextField("Name",text:$words).font(.face(.body)).padding(.horizontal,16).frame(minHeight:48).modifier(KitWell(focus:true,round:24))
        }
    }
    /// A menu with everything a menu can show.
    static var menu:KitPage {
        KitPage(quick:[.init(title:"Cut",icon:"scissors") {},.init(title:"Copy",icon:"doc.on.doc") {},.init(title:"Paste",icon:"doc.on.clipboard",off:true,note:"The clipboard is empty.")],groups:[
            [.init(title:"New folder",icon:"folder",keys:"⇧⌃N") {},.init(title:"Sort by",icon:"arrow.up.arrow.down",page:{ KitPage(groups:[[.init(title:"Name",mark:.chosen) {},.init(title:"Date") {}]]) })],
            [.init(title:"Hidden files",icon:"eye",mark:.on) {},.init(title:"Undo",icon:"arrow.uturn.backward",off:true,note:"There is nothing to undo.")],
            [.init(title:"Delete for good",icon:"trash",danger:true) {}]])
    }
    @MainActor static func show(_ window:UIWindow?) {
        guard ProcessInfo.processInfo.environment["DOT_GALLERY"] != nil, let window else { return }
        let page = UIHostingController(rootView:ScrollView { KitGallery() }.background(SheetKit.paper)); page.modalPresentationStyle = .fullScreen
        window.rootViewController?.present(page,animated:false) { KitMenu.open(page.view,CGRect(x:page.view.bounds.midX,y:120,width:1,height:1)) { menu } }
    }
}
#endif
