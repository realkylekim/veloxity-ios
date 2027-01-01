import PhotosUI
import SwiftUI

/// Another picture for one program: ours, its own on our ground, or one the person brings.
struct IconSheet:View {
    let program:SeamProgram, computer:UUID
    @State private var choice = IconChoice.auto
    @State private var image:UIImage?
    @State private var photo:PhotosPickerItem?
    @State private var picking = false
    @State private var fault = ""
    @Environment(\.dismiss) private var dismiss
    private func say(_ key:String) -> String { ComputerAgent.say(key) }

    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:26) {
                    VStack(spacing:8) {
                        Group { if let image { Image(uiImage:image).resizable().interpolation(.high).scaledToFit() } else { Color.clear } }.frame(width:132,height:132).accessibilityHidden(true)
                        Text(verbatim:program.name).font(.face(.title3)).foregroundStyle(SheetKit.ink)
                        if !fault.isEmpty { Text(verbatim:fault).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
                    }.padding(.top,8)
                    VStack(spacing:0) {
                        way("Automatic","Dot takes the drawing that fits, or makes one from its own icon.",choice == .auto) { set(.auto) }
                        SheetKit.line.frame(height:0.5).padding(.leading,18)
                        way("Its own icon","On the same ground and in the same light as all others.",choice == .adapt) { set(.adapt) }
                        SheetKit.line.frame(height:0.5).padding(.leading,18)
                        HStack(spacing:10) {
                            PhotosPicker(selection:$photo,matching:.images) { other("Choose a photo","photo") }
                            Button { picking = true } label:{ other("Choose a file","folder") }
                        }.padding(14)
                    }.background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:66,maximum:88),spacing:6)],spacing:8) {
                        ForEach(IconGrounds.all.keys.sorted(),id:\.self) { name in
                            Button { set(.pack(name)) } label:{
                                Image(uiImage:SeamIcon.system(name)).resizable().interpolation(.high).scaledToFit().frame(width:60,height:60).padding(4)
                                    .overlay { if choice == .pack(name) { RoundedRectangle(cornerRadius:18,style:.continuous).stroke(SheetKit.tint,lineWidth:2.5) } }
                            }.buttonStyle(.plain).accessibilityLabel(say(Self.names[name] ?? name)).accessibilityAddTraits(choice == .pack(name) ? .isSelected : [])
                        }
                    }
                }.padding(.horizontal,20).padding(.bottom,28).frame(maxWidth:620).frame(maxWidth:.infinity)
            }
            .background(SheetKit.paper.ignoresSafeArea())
            .navigationTitle(say("Change the icon")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button { dismiss() } label:{ Image(icon:"xmark") }.accessibilityLabel(L10n.string("Close",table:.common)) } }
        }
        .task { choice = await IconStore.shared.choice(program.id,computer:computer); image = SeamIcon.image(program,computer) }
        .onReceive(NotificationCenter.default.publisher(for:SeamIcon.ready)) { _ in withAnimation(.easeOut(duration:0.18)) { image = SeamIcon.image(program,computer) } }
        .onChange(of:photo) { _,item in guard let item else { return }; Task { if let data = try? await item.loadTransferable(type:Data.self) { bring(data) } else { fault = say("This picture cannot be used.") }; photo = nil } }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.image]) { result in
            guard case .success(let url) = result else { return }
            let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
            if size < 25_000_000, let data = try? Data(contentsOf:url) { bring(data) } else { fault = say("This picture cannot be used.") }
        }
    }
    private func way(_ title:String,_ note:String,_ on:Bool,_ act:@escaping ()->Void) -> some View {
        Button(action:act) {
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:3) { Text(verbatim:say(title)).font(.face(.body)).foregroundStyle(SheetKit.ink); Text(verbatim:say(note)).font(.face(.footnote)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.leading) }
                Spacer(minLength:8)
                Image(icon:"checkmark").foregroundStyle(SheetKit.tint).opacity(on ? 1 : 0)
            }.padding(.horizontal,18).padding(.vertical,13).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func other(_ title:String,_ icon:String) -> some View { HStack(spacing:8) { Image(icon:icon); Text(verbatim:say(title)).font(.face(.subheadline)).lineLimit(1).minimumScaleFactor(0.8) }.foregroundStyle(SheetKit.ink).frame(maxWidth:.infinity,minHeight:46).padding(.horizontal,8).background(SheetKit.ink.opacity(0.07),in:Capsule()) }
    private func set(_ next:IconChoice) { fault = ""; TouchFeedback.shared.play(.detent); Task { do { try await IconStore.shared.choose(next,for:program.id,computer:computer); choice = next } catch { fault = say("This picture cannot be used.") } } }
    private func bring(_ data:Data) { fault = ""; Task { do { try await IconStore.shared.choose(picture:data,for:program.id,computer:computer); choice = await IconStore.shared.choice(program.id,computer:computer); TouchFeedback.shared.play(.success) } catch { fault = say("This picture cannot be used.") } } }

    private static let names = ["launcher":"All apps","files":"Files","terminal":"Terminal","editor":"Text editor","monitor":"System monitor","keyboard":"Keyboard","windows":"All windows","browser":"Browser","mail":"Mail","picture":"Pictures","video":"Videos","music":"Music","calculator":"Calculator","calendar":"Calendar","settings":"System","archive":"Archive","reader":"Reader","code":"Code","paint":"Drawing","store":"App store","chat":"Chat","sheet":"Spreadsheet","slides":"Presentation","database":"Database","game":"Game","remote":"Remote computer","trash":"Trash","lock":"Lock"]

    @MainActor static func show(_ program:SeamProgram,_ computer:UUID,from view:UIView?) { Self.top(view)?.present(SheetKit.host(IconSheet(program:program,computer:computer)),animated:true) }
    @MainActor static func top(_ view:UIView?) -> UIViewController? { var top = (view?.window ?? UIApplication.shared.homeWindow)?.rootViewController; while let next = top?.presentedViewController { top = next }; return top }
}
