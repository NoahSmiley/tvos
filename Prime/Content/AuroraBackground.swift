import UIKit

/// The app's base canvas: deep, even near-black with a whisper of top-down
/// luminance so the screen reads as a lit stage rather than a dead void.
/// Deliberately monochrome — on a premium streaming UI the artwork is the only
/// source of color (HBO / Apple TV+ discipline). The artwork-driven
/// `AmbientBackground` glow is hosted on top of this view.
final class CinematicBackdrop: UIView {

    /// Faint overhead "house lights" glow, centered above the screen.
    private let glow = CAGradientLayer()
    private var themeObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = AppTheme.background

        glow.type = .radial
        glow.colors = [
            UIColor(white: 1.0, alpha: 0.05).cgColor,
            UIColor(white: 1.0, alpha: 0.018).cgColor,
            UIColor.clear.cgColor
        ]
        glow.locations = [0.0, 0.45, 1.0]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(glow)

        themeObserver = NotificationCenter.default.addObserver(
            forName: .backgroundThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.backgroundColor = AppTheme.background
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Wide ellipse hung above the top edge — most of it is off-screen, so
        // only the soft lower falloff is visible.
        let w = bounds.width * 1.7
        let h = bounds.height * 1.1
        glow.frame = CGRect(x: (bounds.width - w) / 2, y: -h * 0.62, width: w, height: h)
        CATransaction.commit()
    }
}
