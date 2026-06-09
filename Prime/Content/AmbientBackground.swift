import UIKit

/// Ambient color bleed — the signature "how is this so good" effect. A large,
/// very subtle radial-ish glow in a corner of the screen that shifts toward the
/// dominant color of whatever poster is currently focused, the way the Apple TV
/// app tints its background. Deliberately low-opacity so it reads as atmosphere,
/// never as a colored panel.
final class AmbientBackground {

    static let shared = AmbientBackground()
    private init() {}

    private weak var host: UIView?
    private let gradient = CAGradientLayer()
    private var installed = false

    /// Installs the ambient layer at the back of `view`. Call once from the
    /// root view controller.
    func install(in view: UIView) {
        host = view
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.85, y: 0.1)   // top-right anchor
        gradient.endPoint = CGPoint(x: 0.0, y: 1.0)
        gradient.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor]
        gradient.opacity = 0
        // On top of the host's existing layers (e.g. the aurora blobs) so the
        // focused-artwork tint reads, but still behind sibling subviews/content.
        view.layer.addSublayer(gradient)
        installed = true
        layout()
    }

    /// Resize to fill the host. Call from the host's layoutSubviews.
    func layout() {
        guard let host else { return }
        gradient.frame = host.bounds
    }

    /// Animate the glow toward `color`. No-op until installed.
    func apply(_ color: UIColor) {
        guard installed else { return }

        // Cap saturation/brightness so the tint stays atmospheric. Slightly
        // stronger now that it's the only color in an otherwise-mono canvas.
        let tint = color.withAlphaComponent(0.26)

        let colorAnim = CABasicAnimation(keyPath: "colors")
        colorAnim.fromValue = gradient.colors
        colorAnim.toValue = [tint.cgColor, UIColor.clear.cgColor]
        colorAnim.duration = Motion.cinematic
        colorAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        colorAnim.fillMode = .forwards
        colorAnim.isRemovedOnCompletion = false
        gradient.add(colorAnim, forKey: "colors")
        gradient.colors = [tint.cgColor, UIColor.clear.cgColor]

        if gradient.opacity < 1 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = gradient.opacity
            fade.toValue = 1
            fade.duration = Motion.cinematic
            gradient.add(fade, forKey: "opacity")
            gradient.opacity = 1
        }
    }

    /// Fade the glow out (e.g. when focus leaves content entirely).
    func clear() {
        guard installed else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = gradient.opacity
        fade.toValue = 0
        fade.duration = Motion.standard
        gradient.add(fade, forKey: "opacity")
        gradient.opacity = 0
    }
}
