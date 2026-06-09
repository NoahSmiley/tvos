import UIKit

/// Aurora / mesh-gradient backdrop — soft blurred blobs of color that drift
/// slowly behind all content, the way Stripe / Linear / Vercel use them. Deep
/// black still dominates; the color is felt more than seen. Sits at the very
/// back of the root view, below the sidebar and content, so artwork and text
/// stay crisp on top.
final class AuroraBackground: UIView {

    /// One drifting color blob.
    private struct Blob {
        let layer: CAGradientLayer
        let baseCenter: CGPoint   // unit coords (0–1)
        let radius: CGFloat       // fraction of the larger screen dimension
        let drift: CGSize         // unit-space travel amplitude
        let duration: CFTimeInterval
    }

    private var blobs: [Blob] = []

    // Muted jewel tones — saturated enough to register, dark enough to stay
    // tasteful over black. Tuned to feel "premium tech", not "gamer RGB".
    private static let palette: [UIColor] = [
        UIColor(red: 0.42, green: 0.30, blue: 0.75, alpha: 1),  // violet
        UIColor(red: 0.16, green: 0.34, blue: 0.72, alpha: 1),  // deep blue
        UIColor(red: 0.13, green: 0.52, blue: 0.55, alpha: 1),  // teal
        UIColor(red: 0.55, green: 0.24, blue: 0.50, alpha: 1)   // magenta-plum
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        buildBlobs()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildBlobs() {
        // Anchored toward the corners/edges so the screen center (where content
        // lives) stays the darkest and most legible.
        let specs: [(center: CGPoint, radius: CGFloat, drift: CGSize, dur: CFTimeInterval)] = [
            (CGPoint(x: 0.12, y: 0.18), 0.55, CGSize(width: 0.06, height: 0.05), 22),
            (CGPoint(x: 0.88, y: 0.12), 0.50, CGSize(width: 0.05, height: 0.07), 27),
            (CGPoint(x: 0.78, y: 0.92), 0.60, CGSize(width: 0.07, height: 0.05), 31),
            (CGPoint(x: 0.20, y: 0.95), 0.48, CGSize(width: 0.05, height: 0.06), 25)
        ]

        for (i, spec) in specs.enumerated() {
            let color = Self.palette[i % Self.palette.count]
            let g = CAGradientLayer()
            g.type = .radial
            // Opacity is deliberately low — the blobs overlap and the sum should
            // read as a faint wash, never a solid color field.
            g.colors = [
                color.withAlphaComponent(0.28).cgColor,
                color.withAlphaComponent(0.10).cgColor,
                color.withAlphaComponent(0.0).cgColor
            ]
            g.locations = [0.0, 0.45, 1.0]
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1.0, y: 1.0)
            layer.addSublayer(g)
            blobs.append(Blob(layer: g, baseCenter: spec.center, radius: spec.radius,
                              drift: spec.drift, duration: spec.dur))
        }

        // Keep the whole aurora a faint wash — felt, not seen.
        layer.opacity = 0.5
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let dim = max(bounds.width, bounds.height)
        for blob in blobs {
            let size = blob.radius * dim * 2
            let center = CGPoint(x: blob.baseCenter.x * bounds.width,
                                 y: blob.baseCenter.y * bounds.height)
            // setting frame mid-flight would fight the drift animation; only do
            // it before animations are attached.
            blob.layer.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2,
                                      width: size, height: size)
        }
        startDriftingIfNeeded()
    }

    private var drifting = false

    /// Slow, looping, autoreversing position drift per blob — the "aurora"
    /// motion. Phase-offset by index so they don't pulse in unison.
    private func startDriftingIfNeeded() {
        guard !drifting else { return }
        drifting = true
        let dim = max(bounds.width, bounds.height)

        for blob in blobs {
            let dx = blob.drift.width * bounds.width
            let dy = blob.drift.height * bounds.height
            let start = blob.layer.position

            let anim = CABasicAnimation(keyPath: "position")
            anim.fromValue = NSValue(cgPoint: CGPoint(x: start.x - dx, y: start.y - dy))
            anim.toValue = NSValue(cgPoint: CGPoint(x: start.x + dx, y: start.y + dy))
            anim.duration = blob.duration
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            blob.layer.add(anim, forKey: "drift")

            // A gentle breathing scale so the wash isn't static.
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.92
            scale.toValue = 1.08
            scale.duration = blob.duration * 0.8
            scale.autoreverses = true
            scale.repeatCount = .infinity
            scale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            blob.layer.add(scale, forKey: "breathe")
            _ = dim
        }
    }
}
