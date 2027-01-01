import Foundation

/// What an element says about itself, as the page script reports it.
struct PageItem:Sendable {
    var ref = "", role = "", name = "", value = "", href = "", form = ""
    var options:[String] = []
    var secret = false, submits = false, privateForm = false, disabled = false, download = false, inView = true
    var checked:Bool?, expanded:Bool?
    init(_ raw:[String:Any]) {
        ref = raw["ref"] as? String ?? ""; role = raw["role"] as? String ?? ""; name = raw["name"] as? String ?? ""; value = raw["value"] as? String ?? ""; href = raw["href"] as? String ?? ""
        form = raw["form"] as? String ?? ""; options = raw["options"] as? [String] ?? []; secret = raw["secret"] as? Bool ?? false; submits = raw["submits"] as? Bool ?? false
        privateForm = raw["private"] as? Bool ?? false; disabled = raw["disabled"] as? Bool ?? false; download = raw["download"] as? Bool ?? false; inView = raw["inView"] as? Bool ?? true
        checked = raw["checked"] as? Bool; expanded = raw["expanded"] as? Bool
    }
    /// One line for the model.
    var line:String {
        var text = "[\(ref)] \(role)" + (name.isEmpty ? "" : " “\(name)”")
        if role == "heading" { return "# " + name }
        if !value.isEmpty { text += " = “\(value)”" }
        if let checked { text += checked ? " (on)" : " (off)" }
        if let expanded { text += expanded ? " (open)" : " (closed)" }
        if disabled { text += " (disabled)" }
        if secret { text += " (only the person can fill this)" }
        if !options.isEmpty { text += " {" + options.prefix(12).joined(separator:" | ") + "}" }
        if let url = URL(string:href), let host = url.host() { text += " to " + host + String(url.path().prefix(60)) }
        return text
    }
}

/// Decides what an action on a page needs. The page has no say in it.
enum BrowserRules {
    enum Verdict:Equatable { case go, ask(Reason), no(String), person }
    enum Reason:String { case buy, sign, message, post, account, delete, send, download, access }

    /// Words that mark an action with an effect outside the page. A miss is caught by the rule for forms below.
    private static let marks:[(Reason,String)] = [
        (.buy,#"\b(buy|purchase|checkout|check out|place (your )?order|pay|payment|subscribe|donate|add to (cart|basket|bag)|book now|reserve|bid|kaufen|bezahlen|bestellen|warenkorb|acheter|payer|commander|panier|comprar|pagar|carrito|carrinho|acquista|paga|ordina|kopen|betalen|bestel)\b|購買|购买|付款|結帳|结账|結賬|下單|下单|訂閱|订阅|加入購物車|加入购物车|捐款|購入|支払|注文|カート|予約する|구매|결제|주문|장바구니|구독|شراء|ادفع|اشترك|קנה|שלם|הזמן"#),
        (.sign,#"\b(sign ?in|log ?in|sign ?up|register|create (an )?account|continue with (google|apple|facebook|github|microsoft)|anmelden|registrieren|se connecter|connexion|s'inscrire|iniciar sesión|registrarse|entrar|cadastr|accedi|registrati|inloggen|aanmelden)\b|登入|登录|註冊|注册|ログイン|新規登録|로그인|회원가입|تسجيل|התחבר|הרשמ"#),
        (.delete,#"\b(delete|remove|erase|deactivate|close account|unsubscribe|löschen|entfernen|supprimer|eliminar|borrar|excluir|apagar|elimina|verwijder)\b|刪除|删除|移除|削除|삭제|حذف|מחק"#),
        (.post,#"\b(post|publish|tweet|comment|reply|review|upload|share|vote|like|follow|veröffentlichen|publier|publicar|pubblica|plaatsen)\b|發佈|发布|發表|发表|留言|評論|评论|投稿|公開|コメント|게시|댓글|نشر|פרסם"#),
        (.message,#"\b(send|message|email|contact us|submit (a )?(request|ticket)|senden|envoyer|enviar|invia|verstuur)\b|傳送|发送|發送|送信|보내기|إرسال|שלח"#),
        (.account,#"\b(save (changes|settings)|update (profile|password|email)|change (password|email)|confirm|accept|agree|allow|authorize|grant|bestätigen|confirmer|confirmar|conferma|bevestig)\b|儲存|保存|確認|确认|同意|授權|授权|承認|저장|확인|동의|تأكيد|אישור"#)
    ]
    static func reason(_ words:String) -> Reason? {
        let words = words.lowercased()
        return marks.first { words.range(of:$0.1,options:[.regularExpression,.caseInsensitive]) != nil }?.0
    }

    static func press(_ item:PageItem,on page:URL?,mode:BrowserMode,trusted:Bool) -> Verdict {
        if item.disabled { return .no("That is disabled on the page.") }
        let link = item.role == "link" && item.href.hasPrefix("http")
        if item.download { return .ask(.download) }
        if item.privateForm, item.submits { return .ask(.sign) }
        // A plain link only opens a page, unless its words or address say it does more.
        if link { let acts = URL(string:item.href)?.path().range(of:#"/(logout|signout|delete|unsubscribe|remove|cancel)\b"#,options:[.regularExpression,.caseInsensitive]) != nil; return acts ? .ask(.account) : .go }
        let opens = item.expanded != nil || ["tab","option","menuitem"].contains(item.role) || item.name.range(of:#"^(show|see|read|view|load) (more|all|less)|^(next|previous|close|expand|menu)\b|更多|展開|展开|下一|關閉|关闭|もっと|次へ|閉じる|더 보기|닫기"#,options:[.regularExpression,.caseInsensitive]) != nil
        if let reason = reason(item.name), !opens { return mode < .interactive ? .no("Only searching and reading are allowed.") : .ask(reason) }
        if mode < .interactive { return opens || (item.submits && item.form == "get") ? .go : .no("Only searching and reading are allowed. The person can allow clicking in Settings, Intelligence, Browsing.") }
        // Whatever it is called, a form that sends something to a site has an effect there.
        if item.submits, item.form == "post" { return trusted && mode == .autonomous ? .go : .ask(.send) }
        return .go
    }
    static func type(_ item:PageItem,mode:BrowserMode) -> Verdict {
        if item.secret { return .person }
        guard ["field","menu"].contains(item.role) else { return .no("Nothing can be typed there.") }
        return mode < .interactive && item.form == "post" ? .no("Only searching and reading are allowed.") : .go
    }
}
