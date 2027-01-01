import Foundation

/// App-side hook so UserDefaults writes can refresh widgets without importing WidgetKit into every caller.
enum OxygenHooks {
    @MainActor static var republish: (() -> Void)?
}
