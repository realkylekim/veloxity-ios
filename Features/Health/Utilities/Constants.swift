import Foundation
import SwiftUI
import UIKit

nonisolated enum OxygenConstants {
    static let appName = "Veloxity Health"
    static let bundleID = "si.veloxity.chat"

    /// Replace with your Yelp Fusion API key. Leave empty for Apple Maps.
    /// Docs: https://docs.developer.yelp.com/docs/fusion-intro
    static let yelpAPIKeyPlaceholder = "YOUR_YELP_API_KEY"

    static var yelpAPIKey: String {
        let key = Bundle.main.object(forInfoDictionaryKey: "YelpAPIKey") as? String
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == yelpAPIKeyPlaceholder {
            return ""
        }
        return trimmed
    }

    static var isYelpConfigured: Bool { !yelpAPIKey.isEmpty }

    static let uberEatsScheme = "ubereats"
    static let uberEatsFallbackURL = URL(string: "https://www.ubereats.com")!
    static let googleMapsScheme = "comgooglemaps"

    enum MealWindows {
        static let breakfast = 5..<11
        static let lunch = 11..<16
        static let dinner = 16..<22
    }
}

nonisolated enum OxygenColor {
    static let accent = adaptive(0x24644F, 0x9AD7B9)
    static let accentSoft = adaptive(0xDFEFE5, 0x233D34)
    static let glassTint = accent.opacity(0.14)
    static let canvas = adaptive(0xFAF9F4, 0x121B18)
    static let canvasLift = adaptive(0xF0F2EB, 0x19241F)
    static let fieldCard = adaptive(0xFFFFFF, 0x191A1D)
    static let fieldRaised = adaptive(0xF4F5F7, 0x202022)
    static let fieldInk = adaptive(0x172A22, 0xF6F6F0)
    static let fieldSecondary = adaptive(0x52645B, 0xB3C3B9)
    static let onCanvas = fieldInk
    static let onCanvasSecondary = fieldSecondary
    static let warm = adaptive(0xAD502B, 0xFFAA79)
    static let water = adaptive(0x176B8C, 0x83CAE6)
    static let fruit = adaptive(0x9D4866, 0xE997B5)
    static let grain = adaptive(0x946521, 0xECC17B)
    static let inkOnLight = Color(red: 0.075, green: 0.12, blue: 0.10)
    static let formCard = canvas
    static let formInk = fieldInk
    static let formSecondary = fieldSecondary

    static func label(onGlass scheme: ColorScheme) -> Color { fieldInk }

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}
