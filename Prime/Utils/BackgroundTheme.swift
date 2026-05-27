import UIKit

/// User-selectable shades of grey for the app background. Persists to
/// UserDefaults and posts `.backgroundThemeChanged` when the value changes.
enum BackgroundTheme: Int, CaseIterable {
    case trueBlack = 0
    case nearBlack = 1
    case charcoal  = 2
    case graphite  = 3
    case slate     = 4
    case darkGrey  = 5

    var title: String {
        switch self {
        case .trueBlack: return "True Black"
        case .nearBlack: return "Near Black"
        case .charcoal:  return "Charcoal"
        case .graphite:  return "Graphite"
        case .slate:     return "Slate"
        case .darkGrey:  return "Dark Grey"
        }
    }

    var hex: String {
        switch self {
        case .trueBlack: return "#000000"
        case .nearBlack: return "#060606"
        case .charcoal:  return "#101010"
        case .graphite:  return "#161616"
        case .slate:     return "#1c1c1e"
        case .darkGrey:  return "#242424"
        }
    }

    var color: UIColor {
        switch self {
        case .trueBlack: return UIColor(white: 0.000, alpha: 1)
        case .nearBlack: return UIColor(white: 0.024, alpha: 1)
        case .charcoal:  return UIColor(white: 0.063, alpha: 1)
        case .graphite:  return UIColor(white: 0.086, alpha: 1)
        case .slate:     return UIColor(white: 0.110, alpha: 1)
        case .darkGrey:  return UIColor(white: 0.141, alpha: 1)
        }
    }

    static var current: BackgroundTheme {
        BackgroundTheme(rawValue: UserDefaults.standard.integer(forKey: PrimeKeys.backgroundTheme)) ?? .nearBlack
    }

    func save() {
        UserDefaults.standard.set(rawValue, forKey: PrimeKeys.backgroundTheme)
        NotificationCenter.default.post(name: .backgroundThemeChanged, object: nil)
    }
}

extension Notification.Name {
    static let backgroundThemeChanged = Notification.Name("me.athion.prime.backgroundThemeChanged")
}
