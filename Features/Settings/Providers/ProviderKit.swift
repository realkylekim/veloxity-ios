import SwiftUI

/// Words of the provider pages.
func aiText(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.providers) : L10n.filled(key,table:.providers,values) }

/// Where one can go from the list of providers.
enum AIRoom:Hashable {
    case add, service(String), builder(UUID?), provider(UUID), keys(UUID), test(UUID), access(UUID)
    case nearby, models, model(AIModelID), choices, task(AITask), rule(Int?), dots, dot(String,String), several, usage, privacy, journal
    case shield, shieldKinds, shieldWords, shieldTrusted, shieldEach, shieldActivity, shieldMaps, shieldLab
}

/// What the pages show and change. The engine keeps it; this only mirrors it.
@MainActor @Observable final class ProviderStore {
    static let shared = ProviderStore()
    private(set) var state = AIHub.shared.state
    private(set) var isActive = CustomProvider.active
    var fault:String?
    private var watch:[any NSObjectProtocol] = []
    private init() {
        for name in [AIProviderRegistry.changed,IntelligencePolicy.changed] {
            watch.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { _ in MainActor.assumeIsolated { ProviderStore.shared.read() } })
        }
    }
    func read() { state = AIHub.shared.state; isActive = CustomProvider.active }
    /// Does something that can fail, and says so where the person is looking.
    func act(_ body:@escaping () async throws->Void) {
        fault = nil
        Task {
            do { try await body(); read() } catch is CancellationError {} catch { fault = Self.words(error); TouchFeedback.shared.play(.warning) }
        }
    }
    static func words(_ error:any Error) -> String {
        if let fault = error as? AIFault, fault.kind == .rejected, !fault.note.isEmpty { return (fault.errorDescription ?? "") + "\n" + fault.note }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
    func model(_ place:AIPlace?) -> AIModel? { if case .model(let id) = place { state.model(id) } else { nil } }
    func brand(_ place:AIPlace) -> AIProvider? { if case .model(let id) = place { state.provider(id.provider) } else { nil } }
    var hasDevice:Bool { AIDevice.runner != nil }
}

/// The mark of a service, or of something the person set up. A drawing of the app where the brand has none.
struct BrandMark:View {
    let service:String
    var icon:String?
    var name = ""
    var size:CGFloat = 26
    init(_ provider:AIProvider,size:CGFloat = 26) { service = provider.service; icon = provider.icon; name = provider.name; self.size = size }
    init(service:String,name:String = "",size:CGFloat = 26) { self.service = service; self.name = name; self.size = size }
    var body:some View {
        Group {
            if let icon, let image = UIImage(named:"brand." + icon) { Image(uiImage:image).resizable().scaledToFit() }
            else if let icon { Mark(name:icon,size:size * 0.92) }
            else if let image = UIImage(named:"brand." + service) { Image(uiImage:image).resizable().scaledToFit() }
            else if service == "device" { Mark(name:"cpu",size:size * 0.96) }
            else if service != "other", let first = (AICatalogue.entry(service)?.name ?? name).first {
                Text(String(first)).font(.system(size:size * 0.72,weight:.semibold,design:.rounded)).minimumScaleFactor(0.5)
            } else { Mark(name:"server.rack",size:size * 0.92) }
        }
        .frame(width:size,height:size).foregroundStyle(SheetKit.ink).accessibilityHidden(true)
    }
}
struct PlaceMark:View {
    let place:AIPlace
    var size:CGFloat = 26
    var body:some View {
        if let p = ProviderStore.shared.brand(place) { BrandMark(p,size:size) } else { BrandMark(service:"device",size:size) }
    }
}

/// One page of the room. Its own way back stands where every other page of the app has it.
struct RoomPage<Content:View,Tools:View>:View {
    let title:String
    @ViewBuilder let content:Content
    @ViewBuilder let tools:Tools
    @Environment(\.roomBack) private var back
    @Environment(\.roomQuiet) private var quiet
    @Environment(\.accessibilityReduceMotion) private var still
    private var store:ProviderStore { .shared }
    init(_ title:String,@ViewBuilder content:()->Content,@ViewBuilder tools:()->Tools) { self.title = title; self.content = content(); self.tools = tools() }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:26) {
                if let fault = store.fault, !quiet {
                    HStack(alignment:.top,spacing:12) {
                        Mark(name:"exclamationmark.circle",size:20).foregroundStyle(.red)
                        Text(fault).font(.face(.callout)).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                        Button { store.fault = nil } label:{ Mark(name:"xmark",size:14).frame(width:32,height:24) }.accessibilityLabel(L10n.string("Close",table:.common))
                    }.padding(16).background(Color.red.opacity(0.09),in:.rect(cornerRadius:20,style:.continuous)).transition(.opacity)
                }
                content
            }
            .frame(maxWidth:640,alignment:.leading).padding(.horizontal,20).padding(.top,10).padding(.bottom,44).frame(maxWidth:.infinity)
            .animation(still ? nil : .snappy(duration:0.26),value:store.fault)
        }
        .scrollDismissesKeyboard(.interactively).scrollEdgeEffectStyle(.soft,for:.vertical)
        .safeAreaInset(edge:.top,spacing:0) {
            HStack(spacing:10) {
                if let back { RoundGlass(back.closes ? "xmark" : "chevron.left",label:L10n.string(back.closes ? "Close" : "Back",table:.common)) { back.go() } }
                Text(title).font(.face(.headline)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth:.infinity).accessibilityAddTraits(.isHeader)
                HStack(spacing:8) { tools }.frame(minWidth:back == nil ? 0 : 44,minHeight:44,alignment:.trailing)
            }.padding(.horizontal,18).padding(.top,12).padding(.bottom,8)
        }
        .background(SheetKit.paper.ignoresSafeArea()).foregroundStyle(SheetKit.ink).tint(SheetKit.tint)
        .toolbarVisibility(.hidden,for:.navigationBar)
        .onDisappear { store.fault = nil }
    }
}
extension RoomPage where Tools == EmptyView { init(_ title:String,@ViewBuilder content:()->Content) { self.init(title,content:content) { EmptyView() } } }
struct RoomBack { var closes = false; let go:@MainActor ()->Void }
extension EnvironmentValues {
    @Entry var roomBack:RoomBack? = nil
    /// The page beside this one says what went wrong.
    @Entry var roomQuiet = false
    @Entry var roomGo:@MainActor (AIRoom)->Void = { _ in }
}

/// A row that leads on.
struct RoomRow<Lead:View>:View {
    let title:String
    var detail = "", value = ""
    let action:()->Void
    @ViewBuilder let lead:Lead
    @Environment(\.dynamicTypeSize) private var type
    var body:some View {
        Button(action:action) {
            HStack(spacing:14) {
                lead.frame(width:24)
                VStack(alignment:.leading,spacing:3) {
                    Text(title).font(.face(.body)).multilineTextAlignment(.leading)
                    if !detail.isEmpty { Text(detail).font(.face(.footnote)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.leading) }
                    if type.isAccessibilitySize, !value.isEmpty { Text(value).font(.face(.callout)).foregroundStyle(SheetKit.soft) }
                }.frame(maxWidth:.infinity,alignment:.leading)
                if !type.isAccessibilitySize, !value.isEmpty { Text(value).font(.face(.callout)).foregroundStyle(SheetKit.soft).lineLimit(1).truncationMode(.middle).frame(maxWidth:170,alignment:.trailing) }
                Mark(name:"chevron.right",size:13).foregroundStyle(SheetKit.soft.opacity(0.7)).flipsForRightToLeftLayoutDirection(true)
            }
            .padding(.horizontal,16).padding(.vertical,13).frame(minHeight:56).contentShape(Rectangle())
        }.buttonStyle(PlatePress())
    }
}
extension RoomRow where Lead == Mark {
    init(_ icon:String,_ title:String,detail:String = "",value:String = "",action:@escaping ()->Void) { self.init(title:title,detail:detail,value:value,action:action) { Mark(name:icon,size:22) } }
}

/// The one thing to do next on a page.
struct RoomButton:View {
    let title:String
    var busy = false, quiet = false, destructive = false
    let action:()->Void
    var body:some View {
        Button(action:action) {
            ZStack {
                Text(title).font(.face(.body,.medium)).multilineTextAlignment(.center).opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(quiet ? SheetKit.ink : SheetKit.onTint) }
            }.padding(.horizontal,20).padding(.vertical,13).frame(maxWidth:.infinity,minHeight:52)
        }
        .foregroundStyle(destructive ? .red : quiet ? SheetKit.ink : SheetKit.onTint)
        .modifier(GlassShape(shape:Capsule(),tint:quiet || destructive ? nil : SheetKit.tint)).allowsHitTesting(!busy)
    }
}

/// A field on a plate, with its name in front or above.
struct RoomField:View {
    let title:String
    var hint = ""
    @Binding var text:String
    var secret = false, tall = false, code = false
    var least = 2
    @State private var shown = false
    @FocusState private var here:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
            HStack(spacing:8) {
                Group {
                    if secret, !shown { SecureField("",text:$text,prompt:Text(verbatim:hint)).textContentType(.oneTimeCode) }
                    else { TextField("",text:$text,prompt:Text(verbatim:hint),axis:tall ? .vertical : .horizontal).lineLimit(tall ? least...14 : 1...1) }
                }
                .font(code ? .system(.callout,design:.monospaced) : .face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).focused($here).accessibilityLabel(title)
                .onChange(of:text) { _,now in if code { let plain = Self.straight(now); if plain != now { text = plain } } }
                if secret, !text.isEmpty {
                    Button { shown.toggle() } label:{ Mark(name:shown ? "eye.slash" : "eye",size:19).foregroundStyle(SheetKit.soft).frame(width:40,height:28) }.accessibilityLabel(aiText(shown ? "Hide key" : "Show key"))
                }
            }
        }.padding(.horizontal,16).padding(.vertical,12)
        // The whole plate is the field, not only the line of text in it.
        .contentShape(Rectangle()).onTapGesture { here = true }
    }
    /// The keyboard, and many a web page, make quotes pretty. In code they have to be plain.
    static func straight(_ text:String) -> String {
        var plain = text
        for (a,b) in [("\u{2018}","'"),("\u{2019}","'"),("\u{201C}","\""),("\u{201D}","\"")] { plain = plain.replacingOccurrences(of:a,with:b) }
        return plain.hasPrefix("curl") ? plain.replacingOccurrences(of:" \u{2014}",with:" --") : plain
    }
}

/// Numbers the way people say them.
enum AINumber {
    static func money(_ value:Double) -> String { value.formatted(.currency(code:"USD").precision(value > 0 && value < 0.01 ? .significantDigits(1...2) : .fractionLength(2)).locale(AppLocalePreferences.shared.formattingLocale)) }
    static func short(_ value:Int) -> String { value.formatted(.number.notation(.compactName).locale(AppLocalePreferences.shared.formattingLocale)) }
    static func seconds(_ value:Double) -> String { Measurement(value:value,unit:UnitDuration.seconds).formatted(.measurement(width:.narrow,numberFormatStyle:.number.precision(.fractionLength(value < 10 ? 1 : 0)).locale(AppLocalePreferences.shared.formattingLocale))) }
}

extension AIAbility {
    var title:String {
        switch self {
        case .text: aiText("Writes text"); case .reasoning: aiText("Thinks before answering"); case .vision: aiText("Sees pictures"); case .imageMaking: aiText("Makes pictures"); case .imageEditing: aiText("Edits pictures")
        case .hearing: aiText("Understands sound"); case .transcription: aiText("Writes down speech"); case .speech: aiText("Speaks"); case .realtime: aiText("Talks live"); case .videoMaking: aiText("Makes video"); case .videoSeeing: aiText("Watches video")
        case .embeddings: aiText("Compares meaning"); case .reranking: aiText("Ranks results"); case .reading: aiText("Reads text in pictures"); case .translation: aiText("Translates"); case .tools: aiText("Uses tools"); case .parallelTools: aiText("Uses several tools at once")
        case .structured: aiText("Fills in forms exactly"); case .computer: aiText("Operates a computer"); case .webSearch: aiText("Searches the web"); case .code: aiText("Runs code"); case .mixedOutput: aiText("Mixes text and pictures"); case .caching: aiText("Reuses what it has read"); case .streaming: aiText("Answers as it writes")
        }
    }
}
extension AITask {
    var title:String {
        switch self {
        case .chat: aiText("Conversations"); case .reasoning: aiText("Hard questions"); case .coding: aiText("Programming"); case .computer: aiText("Operating computers"); case .companion: aiText("Dots and companions"); case .vision: aiText("Looking at pictures"); case .voice: aiText("Voice conversations"); case .memory: aiText("Tidying memories")
        case .embeddings: aiText("Comparing meaning"); case .research: aiText("Search and research"); case .background: aiText("Work in the background"); case .personal: aiText("Your days and data"); case .speech: aiText("Reading aloud"); case .transcription: aiText("Dictation"); case .image: aiText("Making pictures"); case .video: aiText("Making video"); case .rerank: aiText("Ranking results")
        }
    }
    var icon:String {
        switch self {
        case .chat: "text.bubble"; case .reasoning: "brain"; case .coding: "curlybraces"; case .computer: "desktopcomputer"; case .companion: "companion"; case .vision: "eye"; case .voice: "waveform"; case .memory: "clock.arrow.circlepath"; case .embeddings: "circle.hexagongrid.fill"
        case .research: "text.magnifyingglass"; case .background: "timer"; case .personal: "calendar"; case .speech: "speaker.wave.2"; case .transcription: "mic"; case .image: "photo"; case .video: "film"; case .rerank: "sort.down"
        }
    }
}
extension AIDatum {
    var title:String {
        switch self { case .conversation: aiText("The conversation"); case .photos: aiText("Photos"); case .documents: aiText("Documents"); case .location: aiText("Where you are"); case .health: aiText("Health"); case .memories: aiText("What Dot remembers"); case .toolResults: aiText("What tools find"); case .audio: aiText("Your voice") }
    }
    var icon:String { switch self { case .conversation: "text.bubble"; case .photos: "photo"; case .documents: "doc.text"; case .location: "location"; case .health: "heart"; case .memories: "brain"; case .toolResults: "wrench"; case .audio: "mic" } }
}
extension AIReach { var title:String { switch self { case .device: aiText("On this device"); case .network: aiText("On your network"); case .internet: aiText("On the internet") } } }
