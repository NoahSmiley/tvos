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

    /// Brand glint — reserved for the wordmark dot and nothing else. The UI
    /// chrome itself stays strictly monochrome; color comes from artwork.
    static let accent = UIColor(red: 0.38, green: 0.855, blue: 0.984, alpha: 1)   // #61dafb

    /// Hairline used for chip borders and glass edges.
    static let hairline = UIColor(white: 1.0, alpha: 0.10)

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

    /// Row / shelf header — one consistent voice across every screen.
    static func sectionHeader(_ title: String) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: font(30, weight: .semibold),
            .foregroundColor: UIColor(white: 0.93, alpha: 1),
            .kern: 0.2
        ])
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
            layer.shadowOpacity = 0.6
            layer.shadowRadius = 34
            layer.shadowOffset = CGSize(width: 0, height: 20)
        case .deep:
            layer.shadowOpacity = 0.65
            layer.shadowRadius = 44
            layer.shadowOffset = CGSize(width: 0, height: 26)
        }
        // Explicit path — without one, Core Animation re-derives the shadow
        // from the layer's alpha channel on EVERY frame, which wrecks the
        // frame rate while focused cards tilt and animate at 4K.
        if layer.bounds.width > 0 {
            layer.shadowPath = UIBezierPath(roundedRect: layer.bounds,
                                            cornerRadius: layer.cornerRadius).cgPath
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

    /// The app's signature focus spring — a quick, confident pop with a
    /// touch of overshoot that settles fast.
    static func focusSpring(_ animations: @escaping () -> Void,
                            completion: ((Bool) -> Void)? = nil) {
        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.68,
            initialSpringVelocity: 0.9,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: animations,
            completion: completion
        )
    }

    /// Page-level settle: incoming content eases into place with a hint of
    /// spring — enough life to feel physical, never bouncy.
    static func settle(_ animations: @escaping () -> Void,
                       delay: TimeInterval = 0,
                       completion: ((Bool) -> Void)? = nil) {
        UIView.animate(
            withDuration: 0.55,
            delay: delay,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: animations,
            completion: completion
        )
    }

    /// Staggered rise-and-fade for a column of editorial views (hero text,
    /// detail metadata, episode lists). The cascade is what reads as
    /// "composed", not "loaded".
    static func cascade(_ views: [UIView], distance: CGFloat = 18,
                        stagger: TimeInterval = 0.06, delay: TimeInterval = 0) {
        for (i, view) in views.enumerated() {
            view.alpha = 0
            view.transform = CGAffineTransform(translationX: 0, y: distance)
            UIView.animate(
                withDuration: 0.5,
                delay: delay + Double(i) * stagger,
                usingSpringWithDamping: 0.9,
                initialSpringVelocity: 0.2,
                options: [.allowUserInteraction, .curveEaseOut]
            ) {
                view.alpha = 1
                view.transform = .identity
            }
        }
    }
}

// MARK: - Layout

/// Named layout constants. Replaces magic numbers (80, 48, 40, …) scattered
/// across view controllers so spacing stays consistent and tunable in one place.
enum Layout {
    /// Leading edge for full-bleed content — clears the floating nav rail
    /// (88pt) with comfortable air, and stays overscan-safe.
    static let screenPadding: CGFloat = 120
    /// Trailing edge padding (no rail on the right; just overscan-safe).
    static let trailingPadding: CGFloat = 80
    /// Standard gutter inside rows/sections.
    static let gutter: CGFloat = 48
    /// Vertical spacing between content rows.
    static let sectionSpacing: CGFloat = 40
    /// Inter-card spacing in a horizontal row.
    static let cardSpacing: CGFloat = 32
    /// Corner radius for cards and surfaces.
    static let cornerRadius: CGFloat = 12

    /// Poster card size — sized so ~5.5 cards show across a row (Netflix
    /// density). Oversized cards read as a blown-up phone app, not TV.
    static let posterSize = CGSize(width: 280, height: 420)
    /// 16:9 thumbnail card width (Continue Watching, episodes).
    static let thumbWidth: CGFloat = 480
}

// MARK: - Row focus guide

extension UIView {
    /// Makes a row reachable by vertical focus movement from ANY horizontal
    /// position. The engine's directional search only finds items inside a
    /// narrow cone — standing at the right end of a long row, a short row
    /// above is invisible to it and the press dies. A full-width guide
    /// banded over the row catches the move and redirects into the row;
    /// guides are ignored while the focused item is inside them, so
    /// horizontal browsing within the row is untouched.
    @discardableResult
    func addRowFocusGuide(over target: UIView,
                          preferring environments: [UIFocusEnvironment]) -> UIFocusGuide {
        let guide = UIFocusGuide()
        addLayoutGuide(guide)
        guide.preferredFocusEnvironments = environments
        NSLayoutConstraint.activate([
            guide.topAnchor.constraint(equalTo: target.topAnchor),
            guide.bottomAnchor.constraint(equalTo: target.bottomAnchor),
            guide.leadingAnchor.constraint(equalTo: leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        return guide
    }
}

// MARK: - Focus parallax (remote-driven tilt + specular sheen)

/// The native-premium focus treatment: while an element is focused, the Siri
/// remote's touch surface tilts it in 3D and sweeps a specular highlight across
/// its face — the same physicality the App Store / Netflix top shelf has.
/// Apply on focus, remove on unfocus.
private var parallaxGroupKey: UInt8 = 0
private var specularViewKey: UInt8 = 0

extension UIView {

    /// Adds remote-driven tilt to the receiver and (optionally) a moving
    /// specular sheen inside `container` (a clipped view over the artwork).
    func addFocusParallax(translation: CGFloat = 10,
                          rotation: CGFloat = 0.02,
                          specularIn container: UIView? = nil) {
        removeFocusParallax()

        let xShift = UIInterpolatingMotionEffect(keyPath: "center.x", type: .tiltAlongHorizontalAxis)
        xShift.minimumRelativeValue = -translation
        xShift.maximumRelativeValue = translation
        let yShift = UIInterpolatingMotionEffect(keyPath: "center.y", type: .tiltAlongVerticalAxis)
        yShift.minimumRelativeValue = -translation
        yShift.maximumRelativeValue = translation
        let rotY = UIInterpolatingMotionEffect(keyPath: "layer.transform.rotation.y", type: .tiltAlongHorizontalAxis)
        rotY.minimumRelativeValue = -rotation
        rotY.maximumRelativeValue = rotation
        let rotX = UIInterpolatingMotionEffect(keyPath: "layer.transform.rotation.x", type: .tiltAlongVerticalAxis)
        rotX.minimumRelativeValue = rotation
        rotX.maximumRelativeValue = -rotation

        let group = UIMotionEffectGroup()
        group.motionEffects = [xShift, yShift, rotY, rotX]
        addMotionEffect(group)
        objc_setAssociatedObject(self, &parallaxGroupKey, group, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        if let container {
            let sheen = SpecularSheenView(frame: container.bounds)
            container.addSubview(sheen)
            sheen.fadeIn()
            objc_setAssociatedObject(self, &specularViewKey, sheen, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    func removeFocusParallax() {
        if let group = objc_getAssociatedObject(self, &parallaxGroupKey) as? UIMotionEffectGroup {
            removeMotionEffect(group)
            objc_setAssociatedObject(self, &parallaxGroupKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if let sheen = objc_getAssociatedObject(self, &specularViewKey) as? SpecularSheenView {
            sheen.fadeOutAndRemove()
            objc_setAssociatedObject(self, &specularViewKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }
}

/// Soft radial highlight that drifts opposite the tilt, reading as light
/// playing across the artwork. Lives inside the card's clipped container.
private final class SpecularSheenView: UIView {

    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        alpha = 0

        gradient.type = .radial
        gradient.colors = [
            UIColor(white: 1.0, alpha: 0.14).cgColor,
            UIColor(white: 1.0, alpha: 0.05).cgColor,
            UIColor.clear.cgColor
        ]
        gradient.locations = [0.0, 0.4, 1.0]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        // Oversized so the sheen's edge never shows inside the card.
        let d = max(frame.width, frame.height) * 1.9
        gradient.frame = CGRect(x: (frame.width - d) / 2, y: (frame.height - d) / 2, width: d, height: d)
        layer.addSublayer(gradient)

        // The sheen travels further than the card tilts — light moves faster
        // than the surface it falls on, which is what sells the effect.
        let xMove = UIInterpolatingMotionEffect(keyPath: "center.x", type: .tiltAlongHorizontalAxis)
        xMove.minimumRelativeValue = -frame.width * 0.55
        xMove.maximumRelativeValue = frame.width * 0.55
        let yMove = UIInterpolatingMotionEffect(keyPath: "center.y", type: .tiltAlongVerticalAxis)
        yMove.minimumRelativeValue = -frame.height * 0.45
        yMove.maximumRelativeValue = frame.height * 0.45
        let group = UIMotionEffectGroup()
        group.motionEffects = [xMove, yMove]
        addMotionEffect(group)
    }

    required init?(coder: NSCoder) { fatalError() }

    func fadeIn() {
        UIView.animate(withDuration: Motion.quick) { self.alpha = 1 }
    }

    func fadeOutAndRemove() {
        UIView.animate(withDuration: Motion.quick) {
            self.alpha = 0
        } completion: { _ in
            self.removeFromSuperview()
        }
    }
}
