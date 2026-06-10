import UIKit

final class SidebarMenuButton: UIButton {

    let destination: SidebarDestination?

    private let iconView = UIImageView()
    private let titleLabel2 = UILabel()
    private var isItemSelected = false

    /// Detached while collapsed — against a 40pt-wide button the hidden
    /// label's required leading/trailing would otherwise force the solver to
    /// crush the icon's (lower-priority) width to zero.
    private var titleConstraints: [NSLayoutConstraint] = []

    private let restingColor = UIColor(white: 0.56, alpha: 1)

    init(destination: SidebarDestination) {
        self.destination = destination
        super.init(frame: .zero)
        setupViews(destination: destination)
    }

    required init?(coder: NSCoder) {
        self.destination = nil
        super.init(coder: coder)
    }

    private func setupViews(destination: SidebarDestination) {
        backgroundColor = .clear
        layer.cornerCurve = .continuous
        clipsToBounds = false

        let config = UIImage.SymbolConfiguration(pointSize: 26, weight: .medium)
        iconView.image = UIImage(systemName: destination.iconName, withConfiguration: config)
        iconView.tintColor = restingColor
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel2.text = destination.title
        titleLabel2.font = AppTheme.font(27, weight: .semibold)
        titleLabel2.textColor = restingColor
        titleLabel2.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleLabel2)

        // The icon's fixed 36x36 size needs to yield to UIKit's temporary
        // 0-width layout pass (which fires before the parent sidebar gives
        // the button its real width). .defaultHigh holds against any normal-
        // priority sibling but bows to the temp pass without warning.
        let iconW = iconView.widthAnchor.constraint(equalToConstant: 36)
        iconW.priority = .defaultHigh
        let iconH = iconView.heightAnchor.constraint(equalToConstant: 36)
        iconH.priority = .defaultHigh

        titleConstraints = [
            titleLabel2.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 16),
            titleLabel2.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel2.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16)
        ]

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 64),

            // One fixed anchor for both rail states: the icon centers on the
            // x=44 column (button leading is at x=24; +20 = 44) whether the
            // rail is 88pt or 400pt — icons never shift as it breathes.
            iconView.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconW,
            iconH
        ])
        NSLayoutConstraint.activate(titleConstraints)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // True capsule for the button's CURRENT shape. A hardcoded 32
        // (designed for the wide expanded button) exceeded half the collapsed
        // ~40pt width and rendered the focus fill as a pointed lens.
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    // MARK: - State

    func setSelected(_ selected: Bool, animated: Bool) {
        isItemSelected = selected
        let update = {
            if !self.isFocused {
                self.iconView.tintColor = selected ? .white : self.restingColor
                self.titleLabel2.textColor = selected ? .white : self.restingColor
                self.backgroundColor = .clear
            }
        }

        if animated {
            UIView.animate(withDuration: Motion.quick, animations: update)
        } else {
            update()
        }
    }

    /// Label-constraint toggling only — the icon never moves (fixed column).
    /// Label visibility is phased separately by the caller (labels hide
    /// before the rail narrows and appear after it widens, so text never
    /// slides or re-truncates onscreen).
    func setExpanded(_ expanded: Bool) {
        if expanded {
            NSLayoutConstraint.activate(titleConstraints)
        } else {
            NSLayoutConstraint.deactivate(titleConstraints)
        }
        if !isFocused { backgroundColor = .clear }
    }

    func setLabelAlpha(_ alpha: CGFloat) {
        titleLabel2.alpha = alpha
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                // Solid white capsule with black content — the Apple TV app's
                // sidebar focus. Unambiguous, and expensive-looking because
                // it's pure contrast, not tint.
                self.backgroundColor = .white
                self.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
                self.iconView.tintColor = .black
                self.titleLabel2.textColor = .black
                Shadow.soft.apply(to: self.layer)
            } else {
                self.backgroundColor = .clear
                self.transform = .identity
                self.layer.shadowOpacity = 0
                self.iconView.tintColor = self.isItemSelected ? .white : self.restingColor
                self.titleLabel2.textColor = self.isItemSelected ? .white : self.restingColor
            }
        }, completion: nil)
    }

    override var canBecomeFocused: Bool { true }
}
