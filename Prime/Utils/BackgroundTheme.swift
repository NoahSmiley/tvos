import UIKit

/// User-selectable shades of grey for the app background. Persists to
/// UserDefaults and posts `.backgroundThemeChanged` when the value changes.
///
/// Ordered darkest → lightest. `charcoal` is the brightest option; for anything
/// brighter the foreground text contrast starts to collapse.
enum BackgroundTheme: Int, CaseIterable {
    case trueBlack  = 0
    case nearBlack  = 1   // default — matches athion.me
    case shadow     = 6
    case obsidian   = 7
    case ink        = 8
    case smoke      = 9
    case onyx       = 10
    case charcoal   = 2

    var title: String {
        switch self {
        case .trueBlack: return "True Black"
        case .nearBlack: return "Near Black"
        case .shadow:    return "Shadow"
        case .obsidian:  return "Obsidian"
        case .ink:       return "Ink"
        case .smoke:     return "Smoke"
        case .onyx:      return "Onyx"
        case .charcoal:  return "Charcoal"
        }
    }

    var hex: String {
        switch self {
        case .trueBlack: return "#000000"
        case .nearBlack: return "#060606"
        case .shadow:    return "#080808"
        case .obsidian:  return "#0a0a0a"
        case .ink:       return "#0c0c0c"
        case .smoke:     return "#0d0d0d"
        case .onyx:      return "#0e0e0e"
        case .charcoal:  return "#101010"
        }
    }

    var color: UIColor {
        switch self {
        case .trueBlack: return UIColor(white: 0.000, alpha: 1)
        case .nearBlack: return UIColor(white: 0.024, alpha: 1)
        case .shadow:    return UIColor(white: 0.031, alpha: 1)
        case .obsidian:  return UIColor(white: 0.039, alpha: 1)
        case .ink:       return UIColor(white: 0.047, alpha: 1)
        case .smoke:     return UIColor(white: 0.051, alpha: 1)
        case .onyx:      return UIColor(white: 0.055, alpha: 1)
        case .charcoal:  return UIColor(white: 0.063, alpha: 1)
        }
    }

    static var current: BackgroundTheme {
        // Same unset-key trap as RemoteStreamQuality: 0 decodes as a valid
        // case (.trueBlack), so fresh installs skipped the documented
        // .nearBlack default. Check for a stored value first.
        guard UserDefaults.standard.object(forKey: PrimeKeys.backgroundTheme) != nil else { return .nearBlack }
        return BackgroundTheme(rawValue: UserDefaults.standard.integer(forKey: PrimeKeys.backgroundTheme)) ?? .nearBlack
    }

    func save() {
        UserDefaults.standard.set(rawValue, forKey: PrimeKeys.backgroundTheme)
        NotificationCenter.default.post(name: .backgroundThemeChanged, object: nil)
    }
}

extension Notification.Name {
    static let backgroundThemeChanged = Notification.Name("me.athion.prime.backgroundThemeChanged")
}
