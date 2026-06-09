import UIKit

/// Frosted-glass surface — the core material of the cinematic redesign. Wraps a
/// UIVisualEffectView with a hairline edge and rounded corners so nav rails,
/// panels, and overlays read as layered glass over the artwork beneath, the way
/// the Apple TV app does. Use instead of a flat dark UIView for any chrome that
/// sits on top of content.
final class GlassView: UIView {

    enum Style {
        /// Heavily blurred dark chrome (sidebar, panels).
        case chrome
        /// Lighter, more translucent (overlays atop bright art).
        case overlay
    }

    private let blur: UIVisualEffectView
    private let tint = UIView()

    init(style: Style = .chrome, cornerRadius: CGFloat = Layout.cornerRadius) {
        // tvOS exposes a smaller set of blur styles than iOS — use the dark
        // family (extraDark for heavy chrome, dark/regular for lighter overlays).
        let effect: UIBlurEffect
        switch style {
        case .chrome:  effect = UIBlurEffect(style: .extraDark)
        case .overlay: effect = UIBlurEffect(style: .dark)
        }
        blur = UIVisualEffectView(effect: effect)
        super.init(frame: .zero)

        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true

        blur.frame = bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(blur)

        // A deep, near-opaque dark tint over the blur. Over dark content the
        // blur alone reads as muddy gray noise; a clean dark tint keeps the
        // chrome crisp and lets the gold accent read sharply.
        tint.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        tint.frame = bounds
        tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(tint)

        // Hairline inner edge — the detail that separates premium from flat.
        layer.borderWidth = 1
        layer.borderColor = AppTheme.hairline.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Content added here sits above the blur+tint.
    func addContent(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}
