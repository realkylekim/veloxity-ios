import Foundation

/// System tools share drawings. A category alone says nothing about whose drawing to replace.
enum IconPack {
    private static let tools:[String:String] = {
        let rows = [
            "terminal":"dot-terminal xterm uxterm xfce4-terminal gnome-terminal org.gnome.terminal konsole org.kde.konsole lxterminal utilities-terminal powershell pwsh cmd wt windowsterminal",
            "files":"pcmanfm pcmanfm-qt thunar org.xfce.thunar nautilus org.gnome.nautilus dolphin org.kde.dolphin nemo caja system-file-manager explorer",
            "editor":"mousepad org.xfce.mousepad gedit org.gnome.gedit org.gnome.texteditor gnome-text-editor leafpad xed accessories-text-editor notepad wordpad",
            "monitor":"dot-monitor htop xfce4-taskmanager gnome-system-monitor org.gnome.systemmonitor utilities-system-monitor taskmgr resmon",
            "calculator":"galculator gnome-calculator org.gnome.calculator kcalc mate-calc accessories-calculator calc",
            "archive":"file-roller org.gnome.fileroller xarchiver engrampa ark org.kde.ark",
            "reader":"evince org.gnome.evince papers org.gnome.papers atril xreader okular org.kde.okular qpdfview",
            "picture":"eog org.gnome.eog loupe org.gnome.loupe ristretto org.xfce.ristretto viewnior imv feh",
            "paint":"mspaint gnome-paint drawing kolourpaint org.kde.kolourpaint",
            "settings":"control systemsettings gnome-control-center org.gnome.settings xfce4-settings-manager systemsettingsadminflows",
            "remote":"mstsc msrdc vinagre org.gnome.connections remote-viewer",
            "keyboard":"osk onboard xfce4-keyboard-settings",
            "calendar":"gnome-calendar org.gnome.calendar",
            "store":"gnome-software org.gnome.software synaptic",
            "lock":"xfce4-screensaver-command xlock", "trash":"user-trash user-trash-full"
        ]
        return Dictionary(uniqueKeysWithValues:rows.flatMap { key,names in names.split(separator:" ").map { (String($0),key) } })
    }()

    private static let brands:Set<String> = [
        "firefox","chromium","chrome","brave","vivaldi","opera","msedge","gimp","vlc","code","vscode","codium",
        "libreoffice","soffice","blender","spotify","steam","thunderbird","telegram","telegramdesktop",
        "inkscape","krita","discord","slack","obs","audacity","zoom","teams","signal","whatsapp"
    ]

    /// Paths from the guest are only names. Never resolve one on this machine.
    private static func stem(_ value:String) -> String {
        guard value.utf8.count <= 4096 else { return "" }
        let file = value.split { $0 == "/" || $0 == "\\" }.last ?? ""
        guard file.utf8.count <= 255 else { return "" }
        var name = file.lowercased()
        if name.hasPrefix("||") { name.removeFirst(2) }
        for suffix in [".desktop",".png",".svg",".xpm",".ico","-symbolic",".exe"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return name
    }
    private static func executable(_ name:String) -> String {
        name.replacingOccurrences(of:#"[-_.]?v?[0-9]+([._-][0-9]+)*$"#,with:"",options:.regularExpression)
    }
    private static func branded(_ name:String) -> Bool {
        name.split { ".-_".contains($0) }.contains { brands.contains(String($0)) }
    }
    static func name(for one:SeamProgram) -> String? {
        let id = stem(one.id), icon = stem(one.iconName), program = stem(one.program.isEmpty ? one.id : one.program)
        let bare = executable(program)
        let classes = one.classes.map(stem).sorted()
        if one.icon?.isEmpty == false, !one.shape, ([id,icon,program,bare] + classes).contains(where:branded) { return nil }
        // With no StartupWMClass the window matcher also keeps the id, its tail and the executable.
        let actual = classes.count > 1 && classes.contains(id) ? [] : classes
        for name in [id] + actual + [icon,program,bare] {
            if let match = tools[name] { return match }
        }
        return nil
    }

    /// Specific roles come before umbrella categories, regardless of their order in the desktop file.
    private static let categories = [
        ("terminal","TerminalEmulator"),("files","FileManager FileTools Filesystem"),("archive","Archiving Compression"),
        ("monitor","Monitor SystemMonitor"),("calculator","Calculator"),("calendar","Calendar"),
        ("mail","Email"),("chat","Chat InstantMessaging IRCClient VideoConference"),("browser","WebBrowser"),
        ("remote","RemoteAccess"),("sheet","Spreadsheet"),("slides","Presentation"),("database","Database"),
        ("editor","TextEditor WordProcessor Publishing"),("code","IDE Development Debugger"),
        ("paint","RasterGraphics VectorGraphics 2DGraphics 3DGraphics"),("picture","Photography Graphics Scanning"),
        ("reader","Viewer Literature OCR"),("music","Audio Music Midi Mixer"),("video","Video AudioVideo Player"),
        ("game","Game"),("store","PackageManager"),("lock","Security"),("settings","Settings DesktopSettings"),
        ("editor","Office"),("browser","Network"),("settings","System")
    ]
    private static let formats = [
        ("files","inode/directory"),("reader","application/pdf application/epub+zip application/postscript"),
        ("archive","application/zip application/x-tar application/gzip application/x-7z-compressed application/x-rar"),
        ("mail","message/rfc822 x-scheme-handler/mailto"),("browser","text/html x-scheme-handler/http x-scheme-handler/https"),
        ("sheet","text/csv application/vnd.ms-excel application/vnd.oasis.opendocument.spreadsheet application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
        ("slides","application/vnd.ms-powerpoint application/vnd.oasis.opendocument.presentation application/vnd.openxmlformats-officedocument.presentationml.presentation"),
        ("editor","application/msword application/vnd.oasis.opendocument.text application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
        ("calendar","text/calendar"),("code","application/json text/x-*"),("picture","image/*"),
        ("video","video/*"),("music","audio/*"),("editor","text/*")
    ]
    private static func match(_ values:[String],_ rows:[(String,String)]) -> String? {
        let all = Set(values)
        for (key,words) in rows {
            for word in words.split(separator:" ") {
                if word.last == "*" ? all.contains(where:{ $0.hasPrefix(word.dropLast()) }) : all.contains(String(word)) { return key }
            }
        }
        return nil
    }
    static func kind(of one:SeamProgram) -> String? {
        guard one.shape || one.icon?.isEmpty != false else { return nil }
        return match(one.groups,categories) ?? match(one.types,formats)
    }
}
