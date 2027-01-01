// Receipts, previews and consent prompts are for the person only. Debug reflection is not consent.
protocol ShieldPrivate:CustomReflectable,CustomStringConvertible,CustomDebugStringConvertible {}
extension ShieldPrivate {
    var customMirror:Mirror { Mirror(self,children:[:]) }
    var description:String { "\(Self.self)(••••)" }
    var debugDescription:String { description }
}
extension ShieldWord:ShieldPrivate {}
extension ShieldKnown:ShieldPrivate {}
extension ShieldQuestion:ShieldPrivate {}
extension ShieldResult:ShieldPrivate {}
extension ShieldSpan:ShieldPrivate {}
extension ShieldReceipt:ShieldPrivate {}
extension ShieldSettings:ShieldPrivate {}
extension ShieldSession.Entry:ShieldPrivate {}
extension ToolPrivacyGateway:ShieldPrivate {}
extension PrivacyShield.Plan:ShieldPrivate {}
