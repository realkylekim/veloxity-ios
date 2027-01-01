import Foundation
import os

enum CommandSense {
    // The same shortcut on a field can be its mnemonic, not a command.
    private struct Key:Hashable,Sendable {
        let kind:PartNode.Kind, icon:String, keys:String, name:String
    }
    private static let cache = OSAllocatedUnfairLock(initialState:[Key:PartCommand?]())
    static func read(_ node:PartNode) -> PartCommand? {
        let caption = node.name.isEmpty && [.item,.button,.toggle,.check,.radio].contains(node.kind)
            ? (node.text.isEmpty ? node.tip : node.text) : node.name
        let kind:PartNode.Kind = node.kind == .item && (node.v == true || node.v == false) ? (node.group == nil ? .check : .radio) : node.kind
        let key = Key(kind:kind,icon:node.icon,keys:node.keys,name:caption.utf8.count <= 1024 ? caption : "")
        if let hit = cache.withLock({ $0[key] }) { return hit }
        let command = resolve(key)
        cache.withLock {
            if $0.count >= 2048 { $0.removeAll(keepingCapacity:true) }
            $0.updateValue(command,forKey:key)
        }
        return command
    }
    static func glyph(_ node:PartNode) -> String {
        if let command = read(node) { return command.glyph }
        switch node.kind {
        case .check: return "checkmark.square"
        case .radio: return "circle.inset.filled"
        case .toggle,.switch: return "switch.2"
        case .entry,.text: return "text.cursor"
        case .combo,.spin: return "chevron.up.chevron.down"
        case .slider: return "slider.horizontal.3"
        case .date: return "calendar"
        case .file: return "folder"
        case .menu,.menubar: return "line.3.horizontal"
        case .list,.table,.tree: return "list.bullet"
        case .icons,.grid: return "square.grid.2x2"
        default: return node.submenu ? "chevron.right" : "command.any"
        }
    }
    private static func resolve(_ key:Key) -> PartCommand? {
        var icon = key.icon.lowercased().replacingOccurrences(of:"_",with:"-")[...]
        while !icon.isEmpty {
            if let command = icons[String(icon)] { return command }
            guard let dash = icon.lastIndex(of:"-") else { break }
            icon = icon[..<dash]
        }
        switch key.kind {
        case .button,.item,.check,.radio,.toggle,.menu,.other:
            // What it is called says more than its keys: ctrl+I makes italic in one program and moves a line in another.
            if let command = words[title(key.name).lowercased()] { return command }
            let keys = MenuSense.keys(key.keys)
            if let command = shortcuts[keys], key.name.isEmpty || ![.bold,.italic,.underline].contains(command) { return command }
            if keys == "⌘H", [.check,.toggle].contains(key.kind) { return .showHidden }
        case .search: return .find
        case .color: return .color
        case .font: return .font
        case .link: return .link
        case .terminal: return .terminal
        case .picture,.image: return .image
        default: return nil
        }
        let name = title(key.name).lowercased()
        if let command = words[name] { return command }
        // Undo and Redo often include a description of the last edit.
        if let first = name.split(separator:" ",maxSplits:1).first, let command = words[String(first)],
           [.undo,.redo,.about].contains(command) { return command }
        return nil
    }
    /// Older GTK programs give the number of a ready-made label where others have its words.
    private static let stocked = ["ok":"OK","goto-first":"First","goto-last":"Last","goto-top":"Top","goto-bottom":"Bottom","zoom-100":"Normal size","zoom-fit":"Best fit","revert-to-saved":"Revert","find-and-replace":"Find and replace","sort-ascending":"Sort ascending","dnd":"Drag and drop"]
    private static func stock(_ name:String) -> String? {
        guard name.hasPrefix("gtk-"), name.count > 4, name.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }) else { return nil }
        let word = String(name.dropFirst(4)); if let own = stocked[word] { return own }
        let words = word.replacingOccurrences(of:"-",with:" "); return words.prefix(1).uppercased() + words.dropFirst()
    }
    static func title(_ raw:String) -> String {
        var name = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        for _ in 0..<2 {
            if name.hasSuffix("...") { name.removeLast(3) }
            else if name.last == "…" { name.removeLast() }
            name = name.trimmingCharacters(in:.whitespacesAndNewlines)
            let end = Array(name.suffix(4))
            if end.count == 4, "(（".contains(end[0]), "_&".contains(end[1]), ")）".contains(end[3]) {
                name.removeLast(4); name = name.trimmingCharacters(in:.whitespacesAndNewlines)
            }
        }
        if let stock = stock(name) { return stock }
        guard name.contains("_") || name.contains("&") else { return name }
        var clean = "", marker:Character?
        for c in name {
            if let previous = marker {
                marker = nil
                if previous == c { clean.append(c); continue }
                if c.isWhitespace { clean.append(previous) }
            }
            if c == "_" || c == "&" { marker = c } else { clean.append(c) }
        }
        if let marker { clean.append(marker) }
        return clean
    }
    private static let shortcuts:[String:PartCommand] = [
        "⌘N":.newFile,"⇧⌘N":.newFolder,"⌘T":.newTab,"⌘O":.open,"⌘S":.save,"⇧⌘S":.saveAs,"⌘P":.print,
        "⌘W":.close,"⌘Q":.quit,"⌥F4":.close,"⌘Z":.undo,"⇧⌘Z":.redo,"⌘Y":.redo,
        "⌘Insert":.copy,"⇧Insert":.paste,"⌥⌫":.undo,"⌘X":.cut,"⌘C":.copy,"⌘V":.paste,"⌘A":.selectAll,"⌦":.delete,"⇧⌦":.erase,"F2":.rename,
        "⌥↩":.properties,"⇧⌘C":.copyPath,"⌘F":.find,"⌘G":.goTo,"⌥←":.back,"⌥→":.forward,
        "⌥↑":.up,"⌥↖":.home,"F5":.refresh,"⌘R":.refresh,"F11":.fullScreen,"F1":.help,
        "⌘+":.zoomIn,"⌘=":.zoomIn,"⌘-":.zoomOut,"⌘0":.zoomReset,"⌘B":.bold,"⌘I":.italic,"⌘U":.underline
    ]
    private static func table(_ rows:[(PartCommand,String)]) -> [String:PartCommand] {
        var result:[String:PartCommand] = [:]
        for (command,names) in rows {
            for name in names.split(separator:"|") { result[String(name)] = command }
        }
        return result
    }
    private static let icons = table([
        (.newFile,"document-new|gtk-new|filenew"),(.newFolder,"folder-new|gtk-directory-new|stock-new-dir|folder-add|directory-new"),
        (.newWindow,"window-new|gtk-new-window"),(.newTab,"tab-new|gtk-new-tab|document-new-tab"),
        (.open,"document-open|gtk-open|fileopen|folder-open"),(.openWith,"document-open-with|open-with|gtk-open-with"),
        (.recent,"document-open-recent|gtk-open-recent"),(.save,"document-save|gtk-save|filesave"),
        (.saveAs,"document-save-as|gtk-save-as|filesaveas"),(.saveAll,"document-save-all|gtk-save-all"),
        (.revert,"document-revert|gtk-revert-to-saved"),(.print,"document-print|gtk-print"),
        (.close,"window-close|tab-close|document-close|gtk-close"),(.quit,"application-exit|gtk-quit"),
        (.undo,"edit-undo|gtk-undo"),(.redo,"edit-redo|gtk-redo"),(.cut,"edit-cut|gtk-cut"),(.copy,"edit-copy|gtk-copy"),
        (.paste,"edit-paste|gtk-paste"),(.delete,"edit-delete|gtk-delete"),(.trash,"user-trash|edit-trash|edit-move-to-trash"),
        (.restore,"edit-restore|edit-undo-delete|trash-restore|user-trash-restore"),(.emptyTrash,"user-trash-empty|trash-empty"),
        (.erase,"edit-clear|gtk-clear|edit-delete-permanently"),(.rename,"edit-rename|gtk-rename"),
        (.duplicate,"edit-duplicate|document-duplicate"),(.link,"insert-link|emblem-symbolic-link|edit-link"),
        (.selectAll,"edit-select-all|gtk-select-all"),(.invert,"edit-select-invert|edit-invert-selection"),
        (.properties,"document-properties|gtk-properties|folder-properties"),(.copyPath,"edit-copy-path|edit-copy-location|edit-copy-file-path|edit-copy-filename"),
        (.find,"edit-find|gtk-find|system-search|gtk-search"),(.replace,"edit-find-replace|gtk-find-and-replace"),
        (.goTo,"go-jump|gtk-jump-to|go-location"),(.filter,"view-filter|edit-filter"),
        (.back,"go-previous|gtk-go-back|go-back"),(.forward,"go-next|gtk-go-forward|go-forward"),(.up,"go-up|gtk-go-up"),
        (.home,"go-home|gtk-home|user-home"),(.refresh,"view-refresh|gtk-refresh|view-reload|reload"),
        (.stop,"process-stop|gtk-stop|media-playback-stop|gtk-media-stop"),(.history,"view-history|document-history"),
        (.bookmark,"bookmark-new|user-bookmarks|bookmarks|bookmark"),(.viewIcons,"view-grid|view-icons|view-list-icons|view-icon"),
        (.viewList,"view-list|view-details|view-list-details|view-list-text|view-detailed"),
        (.viewColumns,"view-column|view-columns|view-list-columns"),(.viewGallery,"view-gallery|view-preview|view-preview-thumbnail"),
        (.viewCompact,"view-compact|view-list-compact|view-list-compact-icons"),(.sort,"view-sort|view-sort-by|sort"),
        (.sortAscending,"view-sort-ascending|gtk-sort-ascending|sort-ascending"),(.sortDescending,"view-sort-descending|gtk-sort-descending|sort-descending"),
        (.showHidden,"view-hidden|view-show-hidden|show-hidden|view-reveal|view-visible"),(.zoomIn,"zoom-in|gtk-zoom-in"),
        (.zoomOut,"zoom-out|gtk-zoom-out"),(.zoomReset,"zoom-original|zoom-fit-best|gtk-zoom-100|gtk-zoom-fit"),
        (.fullScreen,"view-fullscreen|view-restore|gtk-fullscreen|gtk-leave-fullscreen"),(.sidebar,"sidebar|view-sidebar|sidebar-show"),
        (.toolbar,"view-toolbar"),(.statusBar,"view-statusbar"),(.split,"view-split"),(.terminal,"utilities-terminal|terminal"),
        (.run,"system-run|gtk-execute|run-build"),(.connect,"network-connect|gtk-connect"),(.disconnect,"network-disconnect|gtk-disconnect"),
        (.download,"folder-download|download|document-download"),(.upload,"upload|document-upload"),
        (.compress,"archive-insert|archive-new|package-x-generic|add-files-to-archive"),(.extract,"archive-extract|extract-archive"),
        (.install,"system-software-install|list-add-package"),(.remove,"list-remove|gtk-remove|system-software-uninstall"),
        (.update,"system-software-update"),(.play,"media-playback-start|gtk-media-play"),(.pause,"media-playback-pause|gtk-media-pause"),
        (.previous,"media-skip-backward|gtk-media-previous"),(.next,"media-skip-forward|gtk-media-next"),
        (.volume,"audio-volume"),(.mute,"audio-volume-muted"),(.record,"media-record|gtk-media-record"),
        (.bold,"format-text-bold|gtk-bold"),(.italic,"format-text-italic|gtk-italic"),(.underline,"format-text-underline|gtk-underline"),
        (.strike,"format-text-strikethrough|gtk-strikethrough"),(.alignLeft,"format-justify-left|gtk-justify-left"),
        (.alignCenter,"format-justify-center|gtk-justify-center"),(.alignRight,"format-justify-right|gtk-justify-right"),
        (.list,"format-list"),(.font,"font|gtk-select-font|preferences-desktop-font"),(.color,"format-text-color|gtk-select-color"),
        (.image,"insert-image|gtk-file-image"),(.table,"insert-table"),(.spelling,"tools-check-spelling|gtk-spell-check"),
        (.lineNumbers,"view-line-numbers"),(.wrap,"format-text-wrap|text-wrap"),(.indent,"format-indent|gtk-indent"),(.outdent,"format-indent-less|gtk-unindent"),
        (.preferences,"preferences|gtk-preferences|settings|configure"),(.extensions,"application-x-addon|preferences-plugin"),
        (.help,"help|gtk-help"),(.about,"help-about|gtk-about"),(.share,"document-share|send-to|share"),
        (.mail,"mail|internet-mail"),(.send,"mail-send|document-send"),(.add,"list-add|gtk-add"),
        (.edit,"gtk-edit|document-edit"),(.minus,"minus"),(.view,"view-visible-mode|view-mode"),(.tools,"tools"),(.info,"dialog-information|gtk-info|dialog-info"),
        (.lock,"changes-prevent|system-lock-screen"),(.endTask,"process-kill|process-end")
    ])
    // These are guest labels to recognize. The guest supplies the text shown to the person.
    private static let words = table([
        (.newFile,"new|new file|new document|create new document|empty file|create document|create new file|create file|新增|新增檔案|建立文件|新建|新建文件|新規|新規作成|새로 만들기|새 파일|nouveau|nouveau fichier|neu|neue datei|nuevo|nuevo archivo|nuovo|nuovo file|novo|novo arquivo|nieuw|nieuw bestand"),
        (.newFolder,"new folder|create new folder|create a new folder|create folder|new directory|create directory|新增資料夾|建立資料夾|建立新資料夾|新建資料夾|新資料夾|新建文件夹|创建文件夹|新しいフォルダー|新しいフォルダ|フォルダーの作成|새 폴더|nouveau dossier|créer un dossier|neuer ordner|ordner erstellen|nueva carpeta|crear carpeta|nuova cartella|nova pasta|nieuwe map"),
        (.newWindow,"new window|新視窗|新建窗口|新しいウィンドウ|새 창|nouvelle fenêtre|neues fenster|nueva ventana|nuova finestra|nova janela|nieuw venster"),
        (.newTab,"new tab|open new tab|新分頁|新建标签页|新しいタブ|새 탭|nouvel onglet|neuer tab|nueva pestaña|nuova scheda|nova aba|novo separador|nieuw tabblad"),
        (.open,"open|open file|開啟|開啟檔案|打开|打开文件|開く|ファイルを開く|열기|ouvrir|öffnen|abrir|apri|openen"),
        (.openWith,"open with|open using|開啟方式|以其他程式開啟|打开方式|プログラムから開く|別のアプリケーションで開く|다른 프로그램으로 열기|ouvrir avec|öffnen mit|abrir con|apri con|abrir com|openen met"),
        (.recent,"recent|open recent|recent files|recent documents|最近使用|最近使用的檔案|最近使用的文件|最近使ったファイル|최근 파일|fichiers récents|zuletzt verwendet|archivos recientes|file recenti|arquivos recentes|recente bestanden"),
        (.save,"save|save file|save document|儲存|存檔|保存|保存する|저장|enregistrer|speichern|guardar|salva|salvar|opslaan"),
        (.saveAs,"save as|另存新檔|另存為|另存为|名前を付けて保存|別名で保存|다른 이름으로 저장|enregistrer sous|speichern unter|guardar como|salva come|salva con nome|salvar como|opslaan als"),
        (.saveAll,"save all|全部儲存|全部保存|すべて保存|모두 저장|tout enregistrer|alles speichern|guardar todo|salva tutto|salvar tudo|alles opslaan"),
        (.revert,"revert|revert to saved|還原至儲存版本|恢复到保存的版本|復帰|되돌리기|rétablir la version enregistrée|zurücksetzen|revertir|ripristina versione|reverter|terugzetten"),
        (.print,"print|列印|打印|印刷|인쇄|imprimer|drucken|imprimir|stampa|afdrukken"),
        (.close,"close|close window|關閉|关闭|閉じる|닫기|fermer|schließen|cerrar|chiudi|fechar|sluiten"),
        (.quit,"exit|quit|exit application|結束|離開|退出|終了|끝내기|종료|quitter|beenden|salir|esci|sair|afsluiten"),
        (.undo,"undo|復原|還原|撤銷|撤消|撤销|元に戻す|실행 취소|annuler|rückgängig|rückgängig machen|deshacer|annulla|desfazer|ongedaan maken"),
        (.redo,"redo|重做|取消復原|重複|重來|重作|やり直す|やり直し|다시 실행|rétablir|refaire|wiederholen|wiederherstellen|rehacer|ripristina|refazer|opnieuw|opnieuw uitvoeren"),
        (.cut,"cut|剪下|剪切|切り取り|잘라내기|couper|ausschneiden|cortar|taglia|knippen"),
        (.copy,"copy|複製|复制|コピー|복사|copier|kopieren|copiar|copia|kopiëren"),
        (.paste,"paste|貼上|粘貼|粘贴|黏貼|貼り付け|붙여넣기|coller|einfügen|pegar|incolla|colar|plakken"),
        (.delete,"delete|del|delete file|刪除|删除|削除|삭제|supprimer|löschen|eliminar|borrar|elimina|excluir|apagar|verwijderen"),
        (.trash,"move to trash|move to the trash|move to wastebasket|move to recycle bin|trash|移至垃圾桶|丟到垃圾桶|移到垃圾桶|移至回收筒|移动到回收站|移到回收站|移至回收站|ゴミ箱へ移動|ごみ箱に移動|휴지통으로 이동|mettre à la corbeille|déplacer vers la corbeille|in den papierkorb verschieben|mover a la papelera|sposta nel cestino|mover para a lixeira|naar prullenbak verplaatsen"),
        (.restore,"restore|restore from trash|還原檔案|恢复|还原|元に戻す（ゴミ箱）|복원|restaurer|aus dem papierkorb wiederherstellen|restaurar|ripristina dal cestino|terugplaatsen"),
        (.erase,"delete permanently|permanently delete|erase|clear|永久刪除|永久删除|完全に削除|영구 삭제|supprimer définitivement|endgültig löschen|eliminar permanentemente|elimina definitivamente|excluir permanentemente|definitief verwijderen"),
        (.emptyTrash,"empty trash|empty the trash|empty recycle bin|清空垃圾桶|清空回收站|ゴミ箱を空にする|휴지통 비우기|vider la corbeille|papierkorb leeren|vaciar la papelera|svuota cestino|esvaziar lixeira|prullenbak legen"),
        (.rename,"rename|rename file|重新命名|更名|重命名|名前の変更|名前を変更|이름 바꾸기|renommer|umbenennen|cambiar nombre|renombrar|rinomina|renomear|naam wijzigen|hernoemen"),
        (.duplicate,"duplicate|duplicate file|製作副本|建立副本|创建副本|複製を作成|복제|dupliquer|duplizieren|duplicar|duplica|dupliceren"),
        (.link,"make link|create link|create shortcut|link|建立連結|建立捷徑|创建链接|创建快捷方式|リンクを作成|바로 가기 만들기|créer un lien|verknüpfung erstellen|crear enlace|crea collegamento|criar link|koppeling maken"),
        (.selectAll,"select all|全選|全选|すべて選択|全て選択|모두 선택|tout sélectionner|alles auswählen|alles markieren|seleccionar todo|seleziona tutto|selecionar tudo|alles selecteren"),
        (.invert,"invert selection|反向選取|反选|選択を反転|선택 반전|inverser la sélection|auswahl umkehren|invertir selección|inverti selezione|inverter seleção|selectie omkeren"),
        (.properties,"properties|file properties|內容|屬性|属性|プロパティ|속성|propriétés|eigenschaften|propiedades|proprietà|propriedades|eigenschappen"),
        (.copyPath,"copy path|copy as path|copy file path|copy full path|copy location|copy file location|copy pathname|copy absolute path|複製路徑|複製位置|复制路径|复制为路径|パスをコピー|경로 복사|copier le chemin|pfad kopieren|copiar ruta|copia percorso|copiar caminho|pad kopiëren"),
        (.find,"find|find in files|search|尋找|搜尋|查找|搜索|検索|찾기|검색|rechercher|chercher|suchen|buscar|trova|cerca|localizar|pesquisar|zoeken"),
        (.replace,"replace|find and replace|find & replace|取代|尋找與取代|替换|查找和替换|置換|바꾸기|remplacer|ersetzen|reemplazar|sostituisci|substituir|vervangen"),
        (.goTo,"go to|go to line|跳至|转到|移動|이동|aller à|gehe zu|ir a|vai a|ir para|ga naar"),
        (.filter,"filter|過濾|筛选|フィルター|필터|filtrer|filtern|filtrar|filtra|filteren"),
        (.back,"back|go back|上一頁|返回|後退|后退|戻る|뒤로|précédent|zurück|atrás|indietro|voltar|terug"),
        (.forward,"forward|go forward|下一頁|前進|前进|進む|앞으로|suivant|vorwärts|adelante|avanti|avançar|vooruit"),
        (.up,"up|up one level|parent folder|open parent|上一層|上層資料夾|上一级|上へ|위로|dossier parent|eine ebene nach oben|subir|su|acima|omhoog"),
        (.home,"home|home folder|家目錄|個人資料夾|主文件夹|ホーム|홈|dossier personnel|persönlicher ordner|inicio|cartella home|pasta pessoal|persoonlijke map"),
        (.refresh,"refresh|reload|重新整理|重新載入|刷新|重新加载|更新|再読み込み|새로 고침|actualiser|recharger|aktualisieren|neu laden|actualizar|ricarica|aggiorna|atualizar|vernieuwen|herladen"),
        (.stop,"stop|停止|중지|arrêter|stopp|detener|ferma|parar|stoppen"),(.history,"history|歷史紀錄|历史记录|履歴|기록|historique|verlauf|historial|cronologia|histórico|geschiedenis"),
        (.bookmark,"bookmark|bookmarks|add bookmark|書籤|书签|ブックマーク|북마크|marque-pages|lesezeichen|marcadores|segnalibri|bladwijzers"),
        (.viewIcons,"icons|icon view|as icons|grid view|large icons|view as icons|icons view|圖示|圖示檢視|图标|图标视图|アイコン表示|아이콘 보기|icônes|symbolansicht|iconos|icone|ícones|pictogrammen"),
        (.viewList,"list|list view|as list|detailed list|detailed list view|details|view as list|view as detailed list|details view|詳細清單|清單檢視|列表视图|详细列表|リスト表示|목록 보기|liste|listenansicht|lista|elenco|lijst"),
        (.viewColumns,"columns|column view|as columns|分欄|列视图|カラム表示|kolommen"),(.viewGallery,"gallery|gallery view|thumbnails|thumbnail view|縮圖|缩略图|galerie|galería|galleria|galeria|galerij"),
        (.viewCompact,"compact|compact view|compact list|compact list view|view as compact list|精簡檢視|紧凑视图|コンパクト表示|vue compacte|kompaktansicht|vista compacta|vista compatta"),
        (.sort,"sort|sort by|arrange items|arrange by|sort files by|排序|排序方式|並べ替え|並び替え|정렬|trier|trier par|sortieren|sortieren nach|ordenar|ordenar por|ordina|ordina per|sorteren|sorteren op"),
        (.sortAscending,"ascending|sort ascending|遞增|升序|昇順|오름차순|croissant|aufsteigend|ascendente|crescente|oplopend"),
        (.sortDescending,"descending|sort descending|遞減|降序|降順|내림차순|décroissant|absteigend|descendente|decrescente|aflopend"),
        (.showHidden,"show hidden|show hidden files|hidden items|顯示隱藏檔|顯示隱藏檔案|显示隐藏文件|隠しファイルを表示|숨김 파일 표시|afficher les fichiers cachés|versteckte dateien anzeigen|versteckte dateien anzeigen lassen|mostrar archivos ocultos|mostra file nascosti|mostrar arquivos ocultos|verborgen bestanden tonen"),
        (.zoomIn,"zoom in|放大|拡大|확대|zoom avant|vergrößern|acercar|ingrandisci|ampliar|inzoomen"),
        (.zoomOut,"zoom out|縮小|缩小|축소|zoom arrière|verkleinern|alejar|riduci|reduzir|uitzoomen"),
        (.zoomReset,"normal size|actual size|reset zoom|100%|原始大小|实际大小|ズームをリセット|taille normale|normale größe"),
        (.fullScreen,"full screen|fullscreen|全螢幕|全屏|フルスクリーン|전체 화면|plein écran|vollbild|pantalla completa|schermo intero|tela cheia|volledig scherm"),
        (.sidebar,"sidebar|side pane|側邊欄|侧边栏|サイドバー|사이드바|barre latérale|seitenleiste|barra lateral|barra laterale|zijbalk"),
        (.toolbar,"toolbar|toolbars|工具列|工具栏|ツールバー|도구 모음|barre d’outils|werkzeugleiste|barra de herramientas|barra degli strumenti|barra de ferramentas|werkbalk"),
        (.statusBar,"statusbar|status bar|狀態列|状态栏|ステータスバー|상태 표시줄|barre d’état|statusleiste|barra de estado|barra di stato|statusbalk"),
        (.split,"split|split view|分割檢視|分割视图|分割表示|分割|화면 분할|geteilte ansicht"),
        (.terminal,"terminal|open terminal|open in terminal|open terminal here|open in terminal here|在此開啟終端機|在终端中打开|端末で開く|터미널에서 열기|ouvrir dans un terminal|im terminal öffnen|abrir en terminal|apri nel terminale|abrir no terminal|openen in terminalvenster"),
        (.run,"run|execute|執行|运行|実行|실행|exécuter|ausführen|ejecutar|esegui|executar|uitvoeren"),
        (.connect,"connect|連線|连接|接続|연결|connecter|verbinden|conectar|connetti|verbinding maken"),(.disconnect,"disconnect|中斷連線|断开连接|切断|연결 끊기|déconnecter|trennen|desconectar|disconnetti|verbinding verbreken"),
        (.download,"download|下載|下载|ダウンロード|다운로드|télécharger|herunterladen|descargar|scarica|baixar|downloaden"),(.upload,"upload|上傳|上传|アップロード|업로드|téléverser|hochladen|subir archivo|carica|enviar arquivo|uploaden"),
        (.extract,"extract|extract here|extract to|extract all|解壓縮|解壓縮至此|解压|解压到此处|展開|ここに展開|압축 풀기|extraire|entpacken|extraer|estrai|extrair|uitpakken"),
        (.compress,"compress|add to archive|create archive|compress to zip file|壓縮|压缩|圧縮|압축|compresser|komprimieren|comprimir|comprimi|compactar|comprimeren"),
        (.install,"install|安裝|安装|インストール|설치|installer|installieren|instalar|installa|installeren"),(.remove,"remove|uninstall|移除|卸载|アンインストール|제거|désinstaller|deinstallieren|desinstalar|disinstalla|verwijder"),
        (.update,"update|更新程式|更新程序|アップデート|업데이트|mettre à jour|aggiornamento|bijwerken"),
        (.play,"play|播放|再生|재생|lire|wiedergabe|reproducir|riproduci|reproduzir|afspelen"),(.pause,"pause|暫停|暂停|一時停止|일시 정지|pausa|pauze"),
        (.previous,"previous|上一個|上一个|前へ|이전|zurück zum vorherigen|anterior|precedente|vorige"),(.next,"next|下一個|下一个|次へ|다음|weiter|siguiente|successivo|próximo|volgende"),
        (.volume,"volume|音量|볼륨|lautstärke|volumen"),(.mute,"mute|靜音|静音|ミュート|음소거|muet|stummschalten|silenciar|muto|dempen"),(.record,"record|錄製|录制|録音|녹음|enregistrer l’audio|aufnehmen|grabar|registra|gravar|opnemen"),
        (.bold,"bold|粗體|粗体|太字|굵게|gras|fett|negrita|grassetto|negrito|vet"),(.italic,"italic|斜體|斜体|斜体字|기울임꼴|italique|kursiv|cursiva|corsivo|itálico|cursief"),
        (.underline,"underline|底線|下划线|下線|밑줄|souligner|unterstrichen|subrayado|sottolineato|sublinhado|onderstrepen"),
        (.strike,"strikethrough|strike through|刪除線|删除线|取り消し線|취소선|barré|durchgestrichen|tachado|barrato|doorhalen"),
        (.alignLeft,"align left|靠左|左对齐|左揃え|aligner à gauche|linksbündig"),(.alignCenter,"center|align center|置中|居中|中央揃え|centrer|zentriert"),(.alignRight,"align right|靠右|右对齐|右揃え|aligner à droite|rechtsbündig"),
        (.list,"bullets|bulleted list|numbered list|項目符號|项目符号|箇条書き"),(.font,"font|字型|字体|フォント|글꼴|police|schriftart|fuente|carattere|fonte|lettertype"),
        (.color,"color|colour|顏色|颜色|色|색상|couleur|farbe|colore|cor|kleur"),(.image,"image|insert image|插入圖片|插入图片|画像|이미지|bild|imagen|immagine|imagem|afbeelding"),
        (.table,"table|insert table|表格|表|표|tabelle|tabla|tabella|tabela|tabel"),(.spelling,"spelling|check spelling|spell check|拼字檢查|拼写检查|スペルチェック|orthographe|rechtschreibung|ortografía|ortografia|spelling controleren"),
        (.lineNumbers,"line numbers|show line numbers|行號|行号|行番号|줄 번호|numéros de ligne|zeilennummern|números de línea|numeri di riga|números de linha|regelnummers"),
        (.wrap,"word wrap|wrap lines|wrap text|自動換行|自动换行|折り返し|자동 줄 바꿈|retour à la ligne automatique|zeilenumbruch|ajuste de línea|a capo automatico|quebra de linha|terugloop"),
        (.indent,"indent|increase indent|增加縮排|增加缩进|インデントを増やす|들여쓰기 늘리기|augmenter le retrait|einzug vergrößern|aumentar sangría|aumenta rientro|aumentar recuo|inspringing vergroten|縮排|缩进|インデント|들여쓰기|retrait|einzug|sangría|rientro|recuo|inspringen"),
        (.outdent,"outdent|unindent|decrease indent|減少縮排|减少缩进|インデントを減らす|내어쓰기|diminuer le retrait|einzug verkleinern|reducir sangría|riduci rientro|diminuir recuo|inspringing verkleinen"),
        (.preferences,"preferences|settings|options|configure|preferences and settings|偏好設定|設定|首選項|首选项|设置|オプション|環境設定|설정|기본 설정|préférences|paramètres|einstellungen|preferencias|configuración|preferenze|impostazioni|preferências|configurações|voorkeuren|instellingen"),
        (.extensions,"extensions|plugins|擴充功能|扩展|拡張機能|확장 기능|erweiterungen|extensiones|estensioni|extensões|extensies"),
        (.help,"help|說明|幫助|帮助|ヘルプ|도움말|aide|hilfe|ayuda|aiuto|ajuda"),(.about,"about|關於|关于|このアプリについて|정보|à propos|über|acerca de|informazioni su|sobre|over"),
        (.share,"share|分享|共享|共有|공유|partager|teilen|compartir|condividi|compartilhar|delen"),(.mail,"mail|email|電子郵件|邮件|メール|메일|courriel|e-mail|correo"),
        (.add,"add|新增項目|添加|追加|추가|ajouter|hinzufügen|añadir|aggiungi|adicionar|toevoegen"),(.minus,"minus|−"),(.edit,"edit|編輯|编辑|編集|편집|édition|bearbeiten|editar|modifica|bewerken"),
        (.view,"view|檢視|查看|表示|보기|affichage|ansicht|ver|visualizza|exibir|beeld"),(.tools,"tools|工具|ツール|도구|outils|werkzeuge|herramientas|strumenti|ferramentas|extra"),
        (.info,"info|information|get info|資訊|信息|詳細情報|informationen|información|informazioni|informações|informatie"),(.lock,"lock|鎖定|锁定|ロック|잠금|verrouiller|sperren|bloquear|blocca|vergrendelen"),
        (.send,"send|send to|傳送|发送|送信|보내기|envoyer|senden|enviar|invia|verzenden"),(.endTask,"end task|end process|kill process|結束工作|结束任务|タスクの終了|작업 끝내기|fin de tâche|task beenden|finalizar tarea|termina attività|finalizar tarefa|taak beëindigen")
    ])
}
