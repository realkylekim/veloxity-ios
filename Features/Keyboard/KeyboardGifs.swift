import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private func say(_ key:String) -> String { KeyWords.say(key) }

/// The GIFs the keyboard can offer. Pictures are chosen in the system's own picker, so the app never sees the library.
struct KeyboardGifPage:View {
    @Bindable var draft:KeyboardDraft
    @State private var key = Giphy.own
    @State private var kept = !Giphy.own.isEmpty
    @State private var refused = false
    @Environment(\.openURL) private var open
    @State private var names = GifShelf.all
    @State private var picked:[PhotosPickerItem] = []
    @State private var files = false
    @State private var editing = false
    @State private var working = false
    @State private var word = ""
    private let columns = [GridItem(.adaptive(minimum:104),spacing:8)]
    var body:some View {
        ProviderPage {
            KeyGroup(title:"GIPHY",note:"When you search, GIPHY receives your words, the keyboard language and your network address, as any website would. It never receives what you type in a message. Opening the page asks for what is popular.") {
                KeySwitch("Search GIPHY from the keyboard","Needs Full Access and a connection.",$draft.settings.giphy).accessibilityIdentifier("gifs.giphy")
            }
            if draft.settings.giphy, Giphy.built.isEmpty { keyPlate }
            Text(say("Your GIFs")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).accessibilityAddTraits(.isHeader).padding(.horizontal,16).padding(.bottom,-10)
            HStack(spacing:10) {
                PhotosPicker(selection:$picked,maxSelectionCount:30,matching:.playbackStyle(.imageAnimated),preferredItemEncoding:.current) { door("photo.on.rectangle",say("From Photos")) }
                    .accessibilityIdentifier("gifs.photos")
                Button { files = true } label:{ door("folder",say("From Files")) }.accessibilityIdentifier("gifs.files")
            }
            .buttonStyle(.plain).disabled(working)
            if working { HStack(spacing:10) { ProgressView(); KeyNote("Making them small enough to send quickly…") }.padding(.horizontal,16) }
            if !word.isEmpty { KeyNote(verbatim:word).padding(.horizontal,16).accessibilityIdentifier("gifs.word") }
            if !names.isEmpty {
                LazyVGrid(columns:columns,spacing:8) {
                    ForEach(names,id:\.self) { name in
                        MovingPicture(url:GifShelf.url(name)).frame(height:92).clipShape(.rect(cornerRadius:16,style:.continuous))
                            .overlay(alignment:.topTrailing) {
                                if editing {
                                    Button { drop(name) } label:{
                                        Image(uiImage:KeyGlyph.close.image(13)).foregroundStyle(.white).frame(width:28,height:28).background(.black.opacity(0.66),in:.circle).frame(width:44,height:44)
                                    }
                                    .buttonStyle(.plain).accessibilityLabel(say("Delete")).transition(.scale(scale:0.6).combined(with:.opacity))
                                }
                            }
                            .contextMenu { Button(role:.destructive) { drop(name) } label:{ Label(say("Delete"),icon:"trash") } }
                            .accessibilityElement(children:.contain).accessibilityLabel("GIF")
                    }
                }
            }
            VStack(alignment:.leading,spacing:12) {
                KeyNote("In the keyboard, open the emoji page and tap GIF. A tap copies one, and you paste it into the message, because iOS lets keyboards type only text.")
                KeyNote("Copying a GIF needs Full Access.")
                KeyNote("Your own GIFs stay on this device.")
            }
            .padding(.horizontal,16)
        }
        .toolbar { if !names.isEmpty { ToolbarItem(placement:.confirmationAction) { Button(L10n.string(editing ? "Done" : "Edit",table:.common)) { withAnimation(.smooth(duration:0.22)) { editing.toggle() } } } } }
        .fileImporter(isPresented:$files,allowedContentTypes:[.gif,.webP,.png],allowsMultipleSelection:true) { result in
            guard case .success(let urls) = result else { return }
            take(urls.map { url in {
                let open = url.startAccessingSecurityScopedResource()
                defer { if open { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf:url)
            } })
        }
        .onChange(of:picked) {
            guard !picked.isEmpty else { return }
            let items = picked
            picked = []
            take(items.map { item in { try? await item.loadTransferable(type:Data.self) } })
        }
    }
    /// This build has no key of its own, so someone brings theirs.
    private var keyPlate:some View {
        KeyGroup(title:"GIPHY key",note:refused ? "The key could not be saved. Unlock the device and try again." : "GIPHY gives every app a key. Create one at developers.giphy.com, choose API and paste it here. It is kept in the keychain of this device.") {
            HStack(spacing:12) {
                SecureField(say("Paste the key"),text:$key).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(keep).accessibilityIdentifier("gifs.key")
                if key != Giphy.own || !kept { Button(say("Save"),action:keep).font(.face(.body,weight:.semibold)).disabled(key.isEmpty && !kept) }
                else { Button(say("Remove")) { key = ""; keep() }.foregroundStyle(SheetKit.soft) }
            }
            .buttonStyle(.plain).frame(minHeight:52)
            Button { if let url = URL(string:"https://developers.giphy.com/dashboard/") { open(url) } } label:{ Text(say("Open developers.giphy.com")).frame(maxWidth:.infinity,minHeight:52,alignment:.leading).contentShape(.rect) }.buttonStyle(.plain)
        }
    }
    private func keep() {
        refused = !Giphy.keep(key)
        key = Giphy.own
        kept = !key.isEmpty
    }
    private func door(_ icon:String,_ title:String) -> some View {
        VStack(spacing:10) { Mark(name:icon,size:26); Text(title).font(.face(.subheadline,weight:.medium)) }
            .frame(maxWidth:.infinity).frame(height:96)
            .background(SheetKit.plate,in:.rect(cornerRadius:SheetKit.corner,style:.continuous)).contentShape(.rect)
    }
    private func drop(_ name:String) {
        GifShelf.remove(name)
        withAnimation(.smooth(duration:0.28)) { names = GifShelf.all; if names.isEmpty { editing = false } }
    }
    private func take(_ loads:[@Sendable () async -> Data?]) {
        working = true
        word = ""
        Task {
            var kept = 0
            for load in loads {
                guard let data = await load() else { continue }
                if await Task.detached(priority:.userInitiated,operation:{ GifShelf.add(data) }).value { kept += 1 }
            }
            working = false
            withAnimation(.smooth(duration:0.28)) { names = GifShelf.all }
            let missed = loads.count - kept
            if missed > 0 { word = GifShelf.all.count >= GifShelf.limit ? say("There is room for 120 GIFs. Delete some to add more.") : say("Some pictures do not move, so they were left out.") }
        }
    }
}

/// Plays a file frame by frame while it is on screen.
private struct MovingPicture:UIViewRepresentable {
    let url:URL?
    final class Screen:UIImageView {
        private var run = 0
        var url:URL? { didSet { if url != oldValue { play() } } }
        override func didMoveToWindow() { super.didMoveToWindow(); play() }
        private func play() {
            run += 1
            guard window != nil, let url else { return }
            let mine = run, still = UIAccessibility.isReduceMotionEnabled
            CGAnimateImageAtURLWithBlock(url as CFURL,nil) { [weak self] _,frame,stop in
                guard let self, mine == run else { stop.pointee = true; return }
                image = UIImage(cgImage:frame)
                if still { stop.pointee = true }
            }
        }
    }
    func makeUIView(context:Context) -> Screen {
        let screen = Screen()
        screen.contentMode = .scaleAspectFill
        screen.clipsToBounds = true
        screen.backgroundColor = TideTheme.floating.color
        screen.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        screen.setContentCompressionResistancePriority(.defaultLow,for:.vertical)
        return screen
    }
    func updateUIView(_ screen:Screen,context:Context) { screen.url = url }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:Screen,context:Context) -> CGSize? { proposal.replacingUnspecifiedDimensions(by:CGSize(width:104,height:92)) }
}
