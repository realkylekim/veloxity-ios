import Foundation

struct ProgramProfile:Equatable,Sendable {
    enum Style:String,Sendable { case files, editor, terminal, monitor, keypad, wizard, form, media, office, workbench, web, plain }
    let role:ProgramKnowledge.Role?
    private(set) var style:Style = .plain, tools:[PartCommand] = [], fills:Set<PartNode.Kind> = []
    private(set) var density:ControlTaste.Density = .regular
    private(set) var findOnTop = false, collapseMenus = false, quietStatus = false

    init(role:ProgramKnowledge.Role?) {
        self.role = role
        switch role {
        case .files:
            style = .files; fills = [.tree,.list,.icons,.table]; findOnTop = true; quietStatus = true; collapseMenus = true
            tools = [.back,.forward,.up,.home,.newFolder,.find,.viewIcons,.viewList,.sort,.refresh,.showHidden]
        case .terminal:
            style = .terminal; fills = [.terminal]; density = .compact; collapseMenus = true
            tools = [.newTab,.copy,.paste,.find,.zoomIn,.zoomOut]
        case .editor:
            style = .editor; fills = [.text]; findOnTop = true; quietStatus = true; collapseMenus = true
            tools = [.save,.undo,.redo,.find,.newFile,.open,.replace,.saveAs]
        case .monitor:
            style = .monitor; fills = [.table]; findOnTop = true; density = .compact; quietStatus = true
            tools = [.refresh,.find,.filter,.properties,.endTask]
        case .browser:
            style = .web; fills = [.canvas,.scroll]; findOnTop = true; collapseMenus = true; quietStatus = true
            tools = [.back,.forward,.refresh,.stop,.home,.newTab,.bookmark,.find,.download]
        case .settings:
            style = .form; findOnTop = true; quietStatus = true; collapseMenus = true
            tools = [.back,.find,.preferences,.help]
        case .ide:
            style = .workbench; fills = [.text,.terminal]; findOnTop = true; density = .compact
            tools = [.save,.undo,.redo,.run,.stop,.find,.replace,.open,.newFile,.terminal,.split]
        case .media:
            style = .media; fills = [.picture,.canvas]; quietStatus = true; collapseMenus = true
            tools = [.previous,.play,.pause,.next,.stop,.volume,.mute,.fullScreen,.open]
        case .calculator:
            style = .keypad; fills = [.grid]; density = .expanded; quietStatus = true; collapseMenus = true
            tools = [.history,.copy,.paste]
        case .archive:
            style = .files; fills = [.table,.list,.tree,.icons]; findOnTop = true; quietStatus = true
            tools = [.extract,.add,.open,.newFile,.up,.find,.properties]
        case .office:
            style = .office; fills = [.text,.table,.canvas]; findOnTop = true; density = .compact
            tools = [.save,.undo,.redo,.find,.bold,.italic,.underline,.font,.color,.alignLeft,.alignCenter,.alignRight,.print]
        case .wizard:
            style = .wizard; fills = [.page]; quietStatus = true; collapseMenus = true
        case nil: break
        }
    }
    static func detect(_ tree:PartTree,program:String) -> ProgramProfile {
        if let role = ProgramKnowledge.role(program) { return ProgramProfile(role:role) }
        return ProgramProfile(role:structure(tree.visible,tree))
    }
    // Installers often put arrows around the names of the navigation buttons.
    static func action(_ name:String) -> String {
        switch name.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:" <>‹›«»")) {
        case "back","上一步","上一步驟","戻る","이전","précédent","zurück","atrás","indietro","voltar","terug": "back"
        case "next","下一步","下一步驟","次へ","다음","suivant","weiter","siguiente","avanti","avançar","volgende": "next"
        case "cancel","取消","キャンセル","취소","annuler","abbrechen","cancelar","annulla","annuleren": "cancel"
        default: ""
        }
    }
    private static func structure(_ parts:[PartNode],_ tree:PartTree) -> ProgramKnowledge.Role? {
        var grid:[String:String] = [:], keys:[String:[String]] = [:], rows:[String:Set<String>] = [:]
        var tab:[String:String] = [:], fields:[String:Int] = [:], labels:[String:Int] = [:], named:[String:Int] = [:]
        var pages = 0, editors:[PartNode] = [], window:CGRect?, hasList = false
        for part in parts {
            let parent = part.parent ?? ""
            grid[part.id] = part.kind == .grid ? part.id : grid[parent]
            tab[part.id] = part.kind == .tabs ? part.id : tab[parent]
            if part.kind == .window { window = part.rect }
            if part.kind == .page || tree[parent]?.kind == .tabs { pages += 1 }
            if part.kind.isList || part.kind == .canvas { hasList = true }
            if part.kind == .text && part.edit && !part.secret { editors.append(part) }
            if part.kind == .button || part.kind == .toggle {
                let name = CommandSense.title(part.name.isEmpty ? part.text : part.name)
                if let id = grid[part.id], name.count == 1, let key = name.first, "0123456789+-*/×÷−=.%".contains(key) {
                    keys[id,default:[]].append(name)
                }
                if let container = tree[parent], container.side != .column && [.box,.grid,.window].contains(container.kind) {
                    rows[parent,default:[]].insert(action(name))
                }
            }
            guard let id = tab[part.id] else { continue }
            if part.kind.isField {
                fields[id,default:0] += 1
                if !part.name.isEmpty { named[id,default:0] += 1 }
            }
            if part.kind == .label && !part.bold && (!part.name.isEmpty || !part.text.isEmpty) { labels[id,default:0] += 1 }
        }
        for buttons in keys.values where buttons.count >= 12 {
            let digits = Set(buttons.filter { Int($0) != nil })
            if digits.count >= 8 && buttons.contains(where:{ Int($0) == nil }) { return .calculator }
        }
        if pages == 1 && rows.values.contains(where:{ $0.isSuperset(of:["back","next","cancel"]) }) { return .wizard }
        for (id,count) in fields where count >= 4 && named[id,default:0] + labels[id,default:0] >= 4 { return .settings }
        if editors.count == 1, !hasList, fields.isEmpty, let box = editors.first?.rect, box.width >= 240, box.height >= 140 {
            if let window, box.width * box.height < window.width * window.height * 0.4 { return nil }
            return .editor
        }
        return nil
    }
}
