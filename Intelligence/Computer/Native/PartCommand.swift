import Foundation

/// What a control of a program does, apart from how that program names, draws or places it.
enum PartCommand:String,Codable,CaseIterable,Sendable {
    case newFile, newFolder, newWindow, newTab, open, openWith, recent, save, saveAs, saveAll, revert, print, close, quit
    case undo, redo, cut, copy, paste, delete, trash, restore, erase, emptyTrash, rename, duplicate, link, selectAll, invert, properties, copyPath
    case find, replace, goTo, filter
    case back, forward, up, home, refresh, stop, history, bookmark
    case viewIcons, viewList, viewColumns, viewGallery, viewCompact, sort, sortAscending, sortDescending, showHidden
    case zoomIn, zoomOut, zoomReset, fullScreen, sidebar, toolbar, statusBar, split
    case terminal, run, connect, disconnect, download, upload, extract, compress, install, remove, update
    case play, pause, next, previous, volume, mute, record
    case bold, italic, underline, strike, alignLeft, alignCenter, alignRight, list, font, color, image, table, spelling, lineNumbers, wrap, indent, outdent
    case preferences, extensions, help, about, share, mail, add, minus, edit, view, tools, info, lock, send, endTask

    /// The drawing of this app for it.
    var glyph:String {
        switch self {
        case .newFile: "doc.badge.plus"; case .newFolder: "folder.badge.plus"; case .newWindow: "window.plus"; case .newTab: "tab.plus"
        case .open: "folder.open"; case .openWith: "square.and.arrow.up.on.square"; case .recent,.history: "clock.arrow.circlepath"; case .save: "disk"; case .saveAs: "disk.pencil"; case .saveAll: "disk.stack"
        case .revert: "arrow.uturn.backward.circle"; case .print: "printer"; case .close: "xmark"; case .quit: "power"
        case .undo: "arrow.uturn.backward"; case .redo: "arrow.uturn.forward"; case .cut: "scissors"; case .copy,.duplicate: "doc.on.doc"; case .paste: "doc.on.clipboard"
        case .delete,.trash: "trash"; case .restore: "trash.restore"; case .erase: "eraser"; case .emptyTrash: "trash.empty"; case .rename,.edit: "pencil"; case .link: "link"
        case .selectAll: "select.all"; case .invert: "select.invert"; case .properties,.info,.about: "info.circle"; case .copyPath: "path"
        case .find: "magnifyingglass"; case .replace: "text.replace"; case .goTo: "arrow.forward.circle"; case .filter: "line.3.horizontal.decrease"
        case .back: "chevron.left"; case .forward: "chevron.right"; case .up: "folder.up"; case .home: "house"; case .refresh,.update: "arrow.clockwise"; case .stop: "stop.circle"; case .bookmark: "bookmark"
        case .viewIcons: "square.grid.2x2"; case .viewList: "list.bullet"; case .viewColumns: "columns"; case .viewGallery: "gallery"; case .viewCompact: "list.compact"
        case .sort: "arrow.up.arrow.down"; case .sortAscending: "sort.up"; case .sortDescending: "sort.down"; case .showHidden: "eye"
        case .zoomIn: "zoom.in"; case .zoomOut: "zoom.out"; case .zoomReset: "viewfinder"; case .fullScreen: "arrow.up.left.and.arrow.down.right"; case .sidebar: "sidebar.leading"; case .toolbar: "rectangle.tophalf.filled"; case .statusBar: "rectangle.bottomhalf.filled"; case .split: "rectangle.split.2x1"
        case .terminal: "terminal"; case .run: "play"; case .connect: "network"; case .disconnect: "link.badge.minus"; case .download: "arrow.down.to.line"; case .upload: "arrow.up.to.line"; case .extract: "archive.open"; case .compress: "archivebox"; case .install: "arrow.down.doc"; case .remove,.minus: "minus"
        case .play: "play.fill"; case .pause: "pause.fill"; case .next: "track.next"; case .previous: "track.previous"; case .volume: "speaker.wave.2"; case .mute: "speaker.slash"; case .record: "record"
        case .bold: "text.bold"; case .italic: "text.italic"; case .underline: "text.underline"; case .strike: "text.strike"; case .alignLeft: "text.alignleft"; case .alignCenter: "text.aligncenter"; case .alignRight: "text.alignright"; case .list: "list.bullet.indent"; case .font: "textformat"; case .color: "paintpalette"; case .image: "photo"; case .table: "tablecells"; case .spelling: "text.check"; case .lineNumbers: "list.number"; case .wrap: "text.wrap"; case .indent: "text.indent"; case .outdent: "text.outdent"
        case .preferences: "gearshape"; case .extensions: "puzzlepiece.extension"; case .help: "questionmark.circle"; case .share: "square.and.arrow.up"; case .mail: "envelope"; case .add: "plus"; case .view: "eye"; case .tools: "wrench"; case .lock: "lock"; case .send: "paperplane"; case .endTask: "xmark.circle"
        }
    }
    var destroys:Bool { [.delete,.trash,.erase,.emptyTrash,.remove,.endTask].contains(self) }
    /// It is about something that is chosen, and means nothing without it.
    var needsChoice:Bool { [.open,.openWith,.cut,.copy,.delete,.trash,.restore,.erase,.rename,.duplicate,.link,.copyPath,.extract,.compress,.endTask].contains(self) }
}

/// A menu as it is shown here: thought over anew, but every item is one of the program's own.
struct MenuPlan:Equatable,Sendable {
    enum Mark:Equatable,Sendable { case none, on, off, chosen, open }
    struct Item:Identifiable,Equatable,Sendable {
        /// The node of the program that is pressed.
        let id:String
        var title:String, command:PartCommand?, icon:String, keys:String, mark:Mark, kids:Bool, danger:Bool, off:Bool
        /// Why it cannot be used now, as a key of the Computer catalog.
        var reason:String?
    }
    /// The few that are used all the time, side by side as pictures at the top.
    var quick:[Item] = [], groups:[[Item]] = []
    /// One sentence instead of many grey lines, as a key of the Computer catalog.
    var hint:String?
    var isEmpty:Bool { quick.isEmpty && groups.allSatisfy(\.isEmpty) }
}

/// What a menu belongs to.
struct MenuSetting:Equatable,Sendable {
    enum Place:Equatable,Sendable { case bar, context(onItem:Bool), popup, submenu }
    var place:Place, role:ProgramKnowledge.Role?, chosen:Int
}

/// How somebody wants the controls of one program. Kept by keys that stay the same when the program starts again.
struct ControlTaste:Codable,Equatable,Sendable {
    enum Density:String,Codable,CaseIterable,Sendable { case compact, regular, expanded }
    enum Size:String,Codable,CaseIterable,Sendable { case small, regular, large }
    var version = 1
    /// Nothing means that the size of the window decides.
    var density:Density?
    /// How much around a control still counts as the control, in points.
    var touch = 44.0
    var tools:[String]?, hidden:Set<String> = [], added:[String] = []
    var names:[String:String] = [:], icons:[String:String] = [:], keys:[String:String] = [:], sizes:[String:Size] = [:]
    /// Keys of controls that a gesture presses.
    var hold:String?, twice:String?, swipeLeading:String?, swipeTrailing:String?
    var sidebar = 232.0, sidebarHidden = false, look:String?
    var isUsual:Bool { var other = ControlTaste(); other.version = version; return self == other }
}
