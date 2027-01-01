import SwiftUI

/// A folder as the file manager shows it: the back, the papers, the front, and what lies on the front.
struct FolderPicture:View {
    var look = FolderLook(), place = "folder", side:CGFloat = 64
    var body:some View {
        ZStack {
            Image(look.hue.isEmpty ? "os.place." + place : "os.hue." + look.hue).resizable().interpolation(.high)
            if !look.hue.isEmpty, !look.sign.isEmpty {
                let size = side * (look.label.isEmpty ? 0.3 : 0.22), at = (look.label.isEmpty ? 304.0 : 268) / 512
                Image("os.sign." + look.sign).resizable().interpolation(.high).frame(width:size,height:size).shadow(color:.black.opacity(0.22),radius:side * 0.006,y:side * 0.008).position(x:side / 2,y:side * at)
            }
            if !look.hue.isEmpty, !look.label.isEmpty { Text(verbatim:look.label).font(.face(size:side * 0.1)).fontWeight(.medium).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5).frame(width:side * 0.74).position(x:side / 2,y:side * (look.sign.isEmpty ? 0.62 : 0.76)) }
        }.frame(width:side,height:side).accessibilityHidden(true)
    }
}

/// The colour, the sign and the label of one folder. They are kept in the folder, so every program there shows them.
struct FolderSheet:View {
    let session:ComputerSession, path:String
    var done:(()->Void)?
    @State private var look = FolderLook()
    @State private var first = FolderLook()
    @State private var busy = true
    @State private var fault = ""
    @Environment(\.dismiss) private var dismiss
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    static let colours = ["ember":"Ember","wine":"Wine","violet":"Violet","indigo":"Indigo","blue":"Blue","cyan":"Cyan","green":"Green","lime":"Lime","amber":"Amber","graphite":"Graphite"]
    private static let signs = ["documents":"Documents","download":"Downloads","desktop":"Desktop","pictures":"Pictures","music":"Music","videos":"Videos","projects":"Projects","workspace":"Workspace","shared":"Shared","artifacts":"Results","home":"Home","templates":"Templates","cloud":"Cloud","bookmark":"Bookmark","star":"Star","heart":"Heart","pulse":"Pulse","lock":"Lock","letters":"Letters","game":"Game"]
    private var name:String { path.split(separator:"/").last.map(String.init) ?? path }
    private var place:String { FolderPlace.place(for:name,path:path,home:(session.link as? LinuxLink)?.home ?? "/home/dot") }

    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:24) {
                    VStack(spacing:2) { FolderPicture(look:look,place:place,side:168); Text(verbatim:name).font(.face(.title3)).foregroundStyle(SheetKit.ink).lineLimit(2).multilineTextAlignment(.center) }.frame(maxWidth:.infinity)
                    if !fault.isEmpty { Text(verbatim:fault).font(.face(.footnote)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity) }
                    part("Colour") {
                        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:5),spacing:4) {
                            ForEach(FolderLook.hues,id:\.self) { hue in
                                Button { change { $0.hue = hue } } label:{ FolderPicture(look:FolderLook(hue:hue),side:52).padding(3).overlay { ring(look.hue == hue) } }.accessibilityLabel(say(Self.colours[hue] ?? hue)).accessibilityAddTraits(look.hue == hue ? .isSelected : [])
                            }
                        }
                    }
                    part("Sign") {
                        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:7),spacing:6) {
                            ForEach([""] + FolderLook.signs,id:\.self) { sign in
                                Button { change { $0.sign = sign; if !sign.isEmpty, $0.hue.isEmpty { $0.hue = "blue" } } } label:{
                                    Group { if sign.isEmpty { Image(icon:"xmark").foregroundStyle(SheetKit.soft) } else { Image("os.sign." + sign).resizable().renderingMode(.template).interpolation(.high).foregroundStyle(SheetKit.ink).frame(width:27,height:27) } }
                                        .frame(maxWidth:.infinity,minHeight:46).background(SheetKit.ink.opacity(look.sign == sign ? 0.12 : 0.05),in:RoundedRectangle(cornerRadius:14,style:.continuous)).overlay { ring(look.sign == sign) }
                                }.accessibilityLabel(say(sign.isEmpty ? "None" : Self.signs[sign] ?? sign)).accessibilityAddTraits(look.sign == sign ? .isSelected : [])
                            }
                        }
                    }
                    part("Label") {
                        TextField(say("A few letters on the folder"),text:Binding(get:{ look.label },set:{ text in look.label = String(text.prefix(24)); if !text.isEmpty, look.hue.isEmpty { look.hue = "blue" } })).font(.face(.body)).submitLabel(.done).padding(.horizontal,16).frame(minHeight:50).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:16,style:.continuous))
                    }
                    if !look.hue.isEmpty { Button { change { $0 = FolderLook() } } label:{ Text(verbatim:say("Back to the usual look")).font(.face(.body)).foregroundStyle(SheetKit.ink).frame(maxWidth:.infinity,minHeight:50).background(SheetKit.ink.opacity(0.07),in:Capsule()) } }
                }.buttonStyle(.plain).padding(.horizontal,20).padding(.bottom,28).frame(maxWidth:620).frame(maxWidth:.infinity).disabled(busy)
            }
            .scrollDismissesKeyboard(.interactively).background(SheetKit.paper.ignoresSafeArea())
            .navigationTitle(say("Folder appearance")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button { dismiss() } label:{ Image(icon:"xmark") }.accessibilityLabel(L10n.string("Close",table:.common)) }
                ToolbarItem(placement:.confirmationAction) { Button { save() } label:{ if busy { ProgressView() } else { Image(icon:"checkmark") } }.disabled(busy || look == first).accessibilityLabel(say("Save")) }
            }
        }
        .task { do { if let link = session.link as? LinuxLink { look = try await link.look(of:path); first = look } } catch { fault = ComputerText.fault(error) }; busy = false }
    }
    private func ring(_ on:Bool) -> some View { RoundedRectangle(cornerRadius:14,style:.continuous).stroke(SheetKit.tint,lineWidth:on ? 2.5 : 0) }
    private func part<V:View>(_ title:String,@ViewBuilder _ body:()->V) -> some View { VStack(alignment:.leading,spacing:10) { Text(verbatim:say(title)).font(.face(.footnote)).foregroundStyle(SheetKit.soft).accessibilityAddTraits(.isHeader); body() } }
    private func change(_ body:(inout FolderLook)->Void) { TouchFeedback.shared.play(.detent); withAnimation(.easeOut(duration:0.16)) { body(&look) } }
    private func save() {
        guard let link = session.link as? LinuxLink else { return }
        busy = true; fault = ""
        Task { do { try await link.dress(path,look); TouchFeedback.shared.play(.success); done?(); dismiss() } catch { fault = ComputerText.fault(error); busy = false } }
    }
    @MainActor static func show(_ session:ComputerSession,_ path:String,from view:UIView?,done:(()->Void)? = nil) { IconSheet.top(view)?.present(SheetKit.host(FolderSheet(session:session,path:path,done:done)),animated:true) }
}
