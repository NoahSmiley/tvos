import UIKit

/// Athion design tokens. Mirrors the web design system:
/// monochrome dark palette + OpenAI Sans typography.
/// Color exceptions documented in /docs/stacks/tvos.
enum AppTheme {

    // MARK: - Colors (mirrors --a-* tokens on athion.me)

    /// Background. User-selectable shade of grey via Settings →
    /// `BackgroundTheme`. Default `#060606` matches athion.me.
    static var background: UIColor { BackgroundTheme.current.color }

    /// Elevated surface (sheets, modals, cards).
    static let surface = UIColor(white: 0.039, alpha: 1)               // #0a0a0a

    /// Slightly lifted surface (input bg, search pill).
    static let inputBackground = UIColor(white: 0.067, alpha: 1)       // #111

    /// Primary text.
    static let text = UIColor(white: 0.784, alpha: 1)                  // #c8c8c8

    /// Secondary / muted text.
    static let textMuted = UIColor(white: 0.510, alpha: 1)             // #828282

    /// Tertiary / metadata text.
    static let textFaint = UIColor(white: 0.333, alpha: 1)             // #555

    /// Headings + active state.
    static let textActive = UIColor.white                              // #fff

    /// Structural divider.
    static let border = UIColor(white: 0.102, alpha: 1)                // #1a1a1a

    /// Stronger border (input, card outline).
    static let borderStrong = UIColor(white: 0.165, alpha: 1)          // #2a2a2a

    /// Errors and destructive actions.
    static let error = UIColor(red: 0.80, green: 0.27, blue: 0.27, alpha: 1)   // #c44

    // MARK: - Cinematic accent (Apple TV+ flagship feel)

    /// Champagne-gold accent — selection indicators, hairlines, the "expensive"
    /// metallic glint. Used sparingly so it reads as luxury, not decoration.
    static let accent = UIColor(red: 0.83, green: 0.69, blue: 0.42, alpha: 1)   // #d4b06b
    static let accentBright = UIColor(red: 0.93, green: 0.81, blue: 0.55, alpha: 1)

    /// Warm-tinted near-black surfaces. Flat #060606 reads flat and cheap; a
    /// faint warm lift gives the dark UI depth under studio art.
    static let surfaceWarm = UIColor(red: 0.055, green: 0.051, blue: 0.047, alpha: 1)

    /// Hairline used for editorial dividers and glass edges.
    static let hairline = UIColor(white: 1.0, alpha: 0.08)

    // MARK: - Documented color exceptions (tvOS-specific semantic state)

    /// LIVE broadcast badge. Universal TV-app convention.
    static let liveRed = UIColor(red: 0.90, green: 0.15, blue: 0.15, alpha: 1)

    /// IMDb-style rating star. Universal review-score convention.
    static let ratingGold = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1)

    /// Connected / healthy operational status.
    static let statusOk = UIColor(red: 0.30, green: 0.80, blue: 0.30, alpha: 1)

    /// Disconnected / unhealthy operational status. Same hue as `error`.
    static let statusBad = error

    // MARK: - Type

    enum FontWeight {
        case light, regular, medium, semibold, bold

        fileprivate var fontName: String {
            switch self {
            case .light:    return "OpenAISans-Light"
            case .regular:  return "OpenAISans-Regular"
            case .medium:   return "OpenAISans-Medium"
            case .semibold: return "OpenAISans-Semibold"
            case .bold:     return "OpenAISans-Bold"
            }
        }
    }

    /// Returns OpenAI Sans at the requested size + weight, or the system font
    /// if the family failed to register (defensive — should not happen).
    static func font(_ size: CGFloat, weight: FontWeight = .regular) -> UIFont {
        UIFont(name: weight.fontName, size: size) ?? .systemFont(ofSize: size, weight: systemFallback(for: weight))
    }

    private static func systemFallback(for weight: FontWeight) -> UIFont.Weight {
        switch weight {
        case .light:    return .light
        case .regular:  return .regular
        case .medium:   return .medium
        case .semibold: return .semibold
        case .bold:     return .bold
        }
    }

    // MARK: - Elevation

    /// Surface tints used to create depth on the otherwise-flat dark UI. A
    /// premium dark interface reads as layered, not a single black plane.
    enum Elevation {
        /// Lifted card / row-hover backing.
        static let low  = UIColor(white: 0.08, alpha: 1)
        /// Sheet / focused-detail panel.
        static let mid  = UIColor(white: 0.11, alpha: 1)
        /// Top-most modal / popover.
        static let high = UIColor(white: 0.15, alpha: 1)
    }

    // MARK: - Type scale

    /// Display-weight title sizes with dramatic contrast — the jump from huge
    /// hero titles to small metadata is what reads as "designed", not default.
    static func display(_ size: CGFloat) -> UIFont {
        let f = font(size, weight: .bold)
        // Tighten tracking on large display type the way premium UIs do.
        return f
    }
}

// MARK: - Shadow

/// Layered drop-shadow presets. Real depth comes from soft, offset, multi-stop
/// shadows — not the hard white glow the app used before.
enum Shadow {
    /// Resting elevation for cards/panels.
    case soft
    /// Focused / lifted element — the poster appears to float forward.
    case lifted
    /// Modal / hero panel.
    case deep

    func apply(to layer: CALayer) {
        layer.shadowColor = UIColor.black.cgColor
        switch self {
        case .soft:
            layer.shadowOpacity = 0.35
            layer.shadowRadius = 16
            layer.shadowOffset = CGSize(width: 0, height: 8)
        case .lifted:
            layer.shadowOpacity = 0.55
            layer.shadowRadius = 30
            layer.shadowOffset = CGSize(width: 0, height: 18)
        case .deep:
            layer.shadowOpacity = 0.6
            layer.shadowRadius = 40
            layer.shadowOffset = CGSize(width: 0, height: 24)
        }
    }
}

// MARK: - Motion

/// Centralized animation timings + the shared spring curve. Hardcoded durations
/// scattered across the app made motion feel inconsistent; routing everything
/// through these makes the whole app move with one intentional rhythm.
enum Motion {
    /// Quick feedback — focus scale, button taps. ~0.25s.
    static let quick: TimeInterval = 0.25
    /// Standard — content fades, overlay show/hide. ~0.4s.
    static let standard: TimeInterval = 0.4
    /// Cinematic — hero cross-dissolves, large reveals. ~0.8s.
    static let cinematic: TimeInterval = 0.8

    /// The app's signature focus spring (slight overshoot, settles fast).
    static func focusSpring(_ animations: @escaping () -> Void,
                            completion: ((Bool) -> Void)? = nil) {
        UIView.animate(
            withDuration: quick,
            delay: 0,
            usingSpringWithDamping: 0.7,
            initialSpringVelocity: 0.4,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: animations,
            completion: completion
        )
    }
}

// MARK: - Layout

/// Named layout constants. Replaces magic numbers (80, 48, 40, …) scattered
/// across view controllers so spacing stays consistent and tunable in one place.
enum Layout {
    /// Edge padding for full-screen content on tvOS (overscan-safe).
    static let screenPadding: CGFloat = 80
    /// Standard gutter inside rows/sections.
    static let gutter: CGFloat = 48
    /// Vertical spacing between content rows.
    static let sectionSpacing: CGFloat = 40
    /// Inter-card spacing in a horizontal row.
    static let cardSpacing: CGFloat = 24
    /// Corner radius for cards and surfaces.
    static let cornerRadius: CGFloat = 12
}
