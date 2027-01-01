import Foundation

/// Window titles are document names, and may be under somebody else's control.
enum ProgramKnowledge {
    enum Role:String,Sendable {
        case files, terminal, editor, monitor, browser, settings, ide, media, calculator, archive, office, wizard
    }
    struct Hints:Equatable,Sendable {
        var fills:PartNode.Kind?, findOnTop = false, quietStatus = false, placesFirst = false
    }
    private static let programs:[String:Role] = {
        var result:[String:Role] = [:]
        func add(_ role:Role,_ names:String) {
            for name in names.split(separator:" ") { result[String(name)] = role }
        }
        add(.files,"pcmanfm pcmanfm-qt thunar org.xfce.thunar nautilus org.gnome.nautilus dolphin org.kde.dolphin caja nemo explorer.exe explorer")
        add(.terminal,"xterm uxterm dot-terminal lxterminal xfce4-terminal org.xfce.terminal gnome-terminal gnome-terminal-server org.gnome.terminal kgx org.gnome.console konsole kitty alacritty cmd.exe powershell.exe pwsh.exe windowsterminal.exe wt.exe")
        add(.editor,"mousepad org.xfce.mousepad gedit org.gnome.gedit gnome-text-editor org.gnome.texteditor leafpad xed pluma kate org.kde.kate kwrite featherpad notepad.exe notepad++.exe wordpad.exe")
        add(.monitor,"lxtask xfce4-taskmanager org.xfce.taskmanager gnome-system-monitor org.gnome.systemmonitor dot-monitor plasma-systemmonitor ksysguard taskmgr.exe resmon.exe procexp.exe procexp64.exe")
        add(.browser,"chromium chromium-browser chromium.exe org.chromium.chromium helium helium.exe helium-browser org.helium_browser.helium firefox firefox-esr firefox-bin org.mozilla.firefox google-chrome google-chrome-stable com.google.chrome brave-browser opera epiphany org.gnome.epiphany midori falkon microsoft-edge chrome.exe firefox.exe msedge.exe brave.exe iexplore.exe")
        add(.settings,"xfce4-settings-manager org.xfce.settingsmanager xfce4-settings-editor xfce4-appearance-settings gnome-control-center org.gnome.settings systemsettings systemsettings5 lxqt-config control.exe systemsettings.exe")
        add(.ide,"code code.exe code-oss code-insiders com.visualstudio.code codium vscodium geany eclipse idea idea64.exe pycharm pycharm64.exe qtcreator devenv.exe")
        add(.media,"vlc vlc.exe org.videolan.vlc mpv mpv.exe celluloid io.github.celluloid_player.celluloid totem org.gnome.totem parole rhythmbox audacious smplayer wmplayer.exe")
        add(.calculator,"gnome-calculator org.gnome.calculator galculator kcalc org.kde.kcalc mate-calc xcalc qalculate-gtk calc.exe calculator.exe calculatorapp.exe")
        add(.archive,"file-roller org.gnome.fileroller xarchiver engrampa ark org.kde.ark peazip 7zfm.exe winrar.exe winzip.exe")
        add(.office,"libreoffice soffice soffice.exe soffice.bin lowriter localc loimpress swriter scalc simpress abiword gnumeric winword.exe excel.exe powerpnt.exe outlook.exe onenote.exe")
        add(.wizard,"msiexec.exe setup setup.exe setup32.exe setup64.exe setupwizard.exe installer.exe install.exe unins000.exe uninst.exe uninstall.exe isetup.exe")
        return result
    }()
    static func role(desktopID:String = "",windowClass:String = "",executable:String = "") -> Role? {
        let file = (executable.replacingOccurrences(of:"\\",with:"/") as NSString).lastPathComponent
        for value in [desktopID,windowClass,file] {
            var key = value.lowercased()
            if key.hasSuffix(".desktop") { key.removeLast(8) }
            if let role = programs[key] { return role }
            if !key.contains(where: \.isWhitespace), key.hasPrefix("libreoffice-") || key.hasPrefix("org.libreoffice.libreoffice.") { return .office }
            if key.hasSuffix("setup.exe") || key.hasSuffix("-installer.exe") { return .wizard }
        }
        return nil
    }
    static func role(_ program:String) -> Role? { role(executable:program) }
    static func hints(_ role:Role?) -> Hints {
        let profile = ProgramProfile(role:role)
        return Hints(fills:profile.fills.count == 1 ? profile.fills.first : nil,findOnTop:profile.findOnTop,
                     quietStatus:profile.quietStatus,placesFirst:role == .files)
    }
}
