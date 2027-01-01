import SwiftUI

/// Puts the questions of the privacy gate in front of the person.
@MainActor enum ProviderWatch {
    static func start() {
        AIConsent.shared.present = { question in await ready(); return await ask(question) }
        AIConsent.shared.preview = { item in await ready(); return await show(item) }
        AIConsent.shared.move = { provider,start in await ready(); return await leave(provider,start) }
        AIConsent.shared.shield = { question in await ready(); return await real(question) }
        AIActivity.shared.covered = { receipt,id in ShieldStore.shared.add(receipt,to:id) }
        Task { await budgets() }
    }
    /// Control Centre, a call or the loading of a model may cover the app for a while. That is not a no.
    private static func ready() async {
        for _ in 0..<240 where top == nil || top?.isBeingPresented == true { try? await Task.sleep(for:.seconds(0.25)) }
    }
    private static var top:UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }
        guard var one = scenes.compactMap({ $0.keyWindow ?? $0.windows.first { !$0.isHidden } }).first?.rootViewController,
              one.viewIfLoaded?.accessibilityIdentifier != "local.loading" else { return nil }
        while let next = one.presentedViewController, !next.isBeingDismissed { one = next }
        return one
    }
    /// Swiping the sheet away is a no.
    private final class Closing:NSObject,UIAdaptivePresentationControllerDelegate {
        let gone:()->Void
        init(_ gone:@escaping ()->Void) { self.gone = gone }
        func presentationControllerDidDismiss(_ presentationController:UIPresentationController) { gone() }
    }
    private static var closing:Closing?
    private static func present<V:View>(tall:Bool,high:CGFloat? = nil,no:@escaping ()->Void,_ make:(@escaping (@escaping ()->Void)->Void)->V) -> Bool {
        guard let host = top else { return false }
        weak var page:UIViewController?
        let one = SheetKit.host(make { after in page?.dismiss(animated:true,completion:after) },tall:tall); page = one
        // Saying no has to be as easy to reach as saying yes.
        if let high { one.sheetPresentationController?.detents = [.custom { min($0.maximumDetentValue,UIFontMetrics.default.scaledValue(for:high)) },.large()] }
        closing = Closing(no); one.presentationController?.delegate = closing
        host.present(one,animated:true); TouchFeedback.shared.play(.warning)
        return true
    }
    private static func ask(_ question:AIPrivacy.Question) async -> AIConsent.Answer {
        await withCheckedContinuation { done in
            var open = true, said = false
            func end(_ answer:AIConsent.Answer) { guard open else { return }; open = false; done.resume(returning:answer) }
            if !present(tall:false,high:426 + CGFloat(question.kinds.count) * 54,no:{ end(.no) },{ shut in ConsentSheet(question:question) { answer in said = true; shut { end(answer) } }.onDisappear { if !said { end(.no) } } }) { end(.no) }
        }
    }
    private static func show(_ item:AIPrivacy.Preview) async -> Bool {
        await withCheckedContinuation { done in
            var open = true, said = false
            func end(_ yes:Bool) { guard open else { return }; open = false; done.resume(returning:yes) }
            if !present(tall:true,no:{ end(false) },{ shut in PreviewSheet(item:item) { yes in said = true; shut { end(yes) } }.onDisappear { if !said { end(false) } } }) { end(false) }
        }
    }
    private static func real(_ question:ShieldQuestion) async -> Bool {
        await withCheckedContinuation { done in
            var open = true, said = false
            func end(_ yes:Bool) { guard open else { return }; open = false; done.resume(returning:yes) }
            if !present(tall:false,high:372 + CGFloat(question.counts.count + 1) * 54,no:{ end(false) },{ shut in ShieldQuestionSheet(question:question) { yes in said = true; shut { end(yes) } }.onDisappear { if !said { end(false) } } }) { end(false) }
        }
    }
    private static func leave(_ provider:AIProvider,_ start:AIReach) async -> Bool {
        await withCheckedContinuation { done in
            var open = true, said = false
            func end(_ yes:Bool) { guard open else { return }; open = false; done.resume(returning:yes) }
            if !present(tall:false,high:330,no:{ end(false) },{ shut in MoveSheet(provider:provider,start:start) { yes in said = true; shut { end(yes) } }.onDisappear { if !said { end(false) } } }) { end(false) }
        }
    }
    private static func budgets() async {
        guard let book = try? AIHub.shared.engine().usage else { return }
        for await one in await book.warnings() {
            let text = one.spent >= one.budget.limit ? aiText("Your budget of %@ is used up.",AINumber.money(one.budget.limit)) : aiText("%1$@ of your %2$@ budget is used.",AINumber.money(one.spent),AINumber.money(one.budget.limit))
            UIAccessibility.post(notification:.announcement,argument:text)
            guard let host = top else { continue }
            let alert = UIAlertController(title:aiText("Budget"),message:text,preferredStyle:.alert)
            alert.addAction(UIAlertAction(title:L10n.string("OK",table:.common),style:.default))
            alert.addAction(UIAlertAction(title:aiText("Usage and costs"),style:.default) { _ in ProvidersRoom.show(host,at:.usage) })
            host.present(alert,animated:true)
        }
    }
}

struct ConsentSheet:View {
    let question:AIPrivacy.Question, answer:(AIConsent.Answer)->Void
    var body:some View {
        SheetPage(title:aiText("Send this?"),close:{ answer(.no) }) {
            VStack(spacing:12) {
                BrandMark(question.provider,size:46)
                Text(aiText("To answer, %@ would get this:",question.provider.name)).font(.face(.title3,.medium)).multilineTextAlignment(.center)
            }.frame(maxWidth:.infinity).padding(.top,6)
            Plate(note:question.provider.reach == .internet ? aiText("It goes straight from this device to %@.",URL(string:question.provider.base)?.host() ?? question.provider.name) : question.provider.reach.title) {
                let kinds = question.kinds.sorted { $0.rawValue < $1.rawValue }
                ForEach(kinds,id:\.self) { kind in if kind != kinds.first { PlateLine(inset:54) }; PlateRow(icon:kind.icon,title:kind.title) }
            }
            VStack(spacing:10) {
                RoomButton(title:aiText("For this conversation")) { answer(.once) }
                RoomButton(title:aiText("Always for this provider"),quiet:true) { answer(.always) }
                RoomButton(title:aiText("Don’t send"),quiet:true) { answer(.no) }
            }
        }
    }
}
/// Asked when another model is chosen in the middle of a conversation that stayed close by until now.
struct MoveSheet:View {
    let provider:AIProvider, start:AIReach, answer:(Bool)->Void
    var body:some View {
        SheetPage(title:aiText("Continue with %@?",provider.name),close:{ answer(false) }) {
            VStack(spacing:14) {
                HStack(spacing:18) {
                    Mark(name:start == .device ? "iphone" : "wifi",size:30).foregroundStyle(SheetKit.soft)
                    Mark(name:"arrow.right",size:20).foregroundStyle(SheetKit.soft)
                    BrandMark(provider,size:46)
                }.accessibilityHidden(true)
                Text(start == .device ? aiText("This conversation began on this device. To go on, everything said in it is sent to %@.",provider.name) : aiText("This conversation began on your network. To go on, everything said in it is sent to %@.",provider.name))
                    .font(.face(.body)).multilineTextAlignment(.center)
            }.frame(maxWidth:.infinity).padding(.top,6).padding(.horizontal,8)
            VStack(spacing:10) {
                RoomButton(title:aiText("Send")) { answer(true) }
                RoomButton(title:aiText("Don’t send"),quiet:true) { answer(false) }
            }
        }
    }
}
struct PreviewSheet:View {
    let item:AIPrivacy.Preview, answer:(Bool)->Void
    var body:some View {
        SheetPage(title:aiText("What will be sent"),close:{ answer(false) }) {
            Plate {
                PlateRow(title:aiText("To")) { HStack(spacing:9) { BrandMark(item.provider,size:22); Text(item.provider.name).font(.face(.body)) } }; PlateLine()
                PlateRow(title:aiText("Size")) { Text(aiText("about %@ tokens",L10n.number(item.tokens))).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                if item.masked > 0 { PlateLine(); PlateRow(title:aiText("Covered details")) { Text(L10n.number(item.masked)).font(.face(.body)).foregroundStyle(SheetKit.soft) } }
            }
            VStack(spacing:10) { RoomButton(title:aiText("Send")) { answer(true) }; RoomButton(title:aiText("Don’t send"),quiet:true) { answer(false) } }
            // The newest words first: they are what the person is about to let go. The rules are the same every time.
            ForEach(Array(item.request.messages.enumerated().reversed()),id:\.offset) { _,one in
                let media = one.parts.filter { if case .media = $0 { true } else { false } }.count
                words(one.role == .assistant ? aiText("The model said") : one.role == .tool ? aiText("What tools found") : aiText("You said"),one.text + (media > 0 ? "\n" + aiText("%@ attachments",L10n.number(media)) : ""))
            }
            if !item.request.system.isEmpty { words(aiText("Rules and background"),item.request.system) }
        }
    }
    private func words(_ title:String,_ text:String) -> some View { Plate(title:title) { Text(text.trimmingCharacters(in:.whitespacesAndNewlines)).font(.face(.callout)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(16) } }
}
