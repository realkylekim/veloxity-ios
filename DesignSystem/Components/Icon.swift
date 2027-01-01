import SwiftUI
import UIKit

/// The icons of Veloxity. They are drawn in Scripts/Icons and are part of the app; none come from the system.
/// Like text they follow the size and weight they are asked for.
extension UIImage {
    convenience init?(icon name:String,withConfiguration configuration:UIImage.Configuration? = nil) { self.init(named:"vx."+name,in:nil,with:configuration) }
}
extension Image {
    /// Says nothing to VoiceOver by itself. What it stands for is the label of its button or row.
    init(icon name:String) { self.init(decorative:"vx."+name) }
}
extension Label where Title == Text, Icon == Image {
    init(_ title:LocalizedStringKey,icon:String) { self.init { Text(title) } icon:{ Image(icon:icon) } }
    @_disfavoredOverload init<S:StringProtocol>(_ title:S,icon:String) { self.init { Text(title) } icon:{ Image(icon:icon) } }
}
extension Button where Label == SwiftUI.Label<Text,Image> {
    init(_ title:LocalizedStringKey,icon:String,role:ButtonRole? = nil,action:@escaping @MainActor ()->Void) { self.init(role:role,action:action) { SwiftUI.Label(title,icon:icon) } }
    @_disfavoredOverload init<S:StringProtocol>(_ title:S,icon:String,role:ButtonRole? = nil,action:@escaping @MainActor ()->Void) { self.init(role:role,action:action) { SwiftUI.Label(title,icon:icon) } }
}
#if !os(watchOS)
extension UIBarButtonItem {
    convenience init(icon:String,_ name:String,action:@escaping ()->Void) {
        self.init(primaryAction:UIAction(title:name,image:UIImage(icon:icon)) { _ in action() })
        title = nil; accessibilityLabel = name
    }
}
/// Parts that open, with our own chevron.
struct OwnDisclosure:DisclosureGroupStyle {
    func makeBody(configuration c:Configuration) -> some View {
        VStack(alignment:.leading,spacing:0) {
            Button { withAnimation(.snappy(duration:0.26)) { c.isExpanded.toggle() } } label:{
                HStack(spacing:8) { c.label; Spacer(minLength:8); Image(icon:"chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(c.isExpanded ? 90 : 0)) }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityValue(L10n.string(c.isExpanded ? "accessibility.dot_watch_app.expanded" : "accessibility.dot_watch_app.collapsed",table:.accessibility))
            if c.isExpanded { c.content }
        }
    }
}
#endif
