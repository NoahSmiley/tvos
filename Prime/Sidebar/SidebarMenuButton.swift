import UIKit

final class SidebarMenuButton: UIButton {

    let destination: SidebarDestination?

    private let iconView = UIImageView()
    private let titleLabel2 = UILabel()
    private let selectionBar = UIView()   // gold accent bar for the selected tab
    private var isItemSelected = false

    private var isCollapsed = false
    private var iconLeadingConstraint: NSLayoutConstraint!
    private var iconCenterXConstraint: NSLayoutConstraint!

    private let restingColor = UIColor(white: 0.64, alpha: 1)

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
        layer.cornerRadius = 14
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

        // Gold selection bar — sits at the leading edge, fades in when selected.
        selectionBar.backgroundColor = AppTheme.accent
        selectionBar.layer.cornerRadius = 2
        selectionBar.alpha = 0
        selectionBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(selectionBar)

        addSubview(iconView)
        addSubview(titleLabel2)

        NSLayoutConstraint.activate([
            selectionBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            selectionBar.centerYAnchor.constraint(equalTo: centerYAnchor),
            selectionBar.widthAnchor.constraint(equalToConstant: 4),
            selectionBar.heightAnchor.constraint(equalToConstant: 28)
        ])

        iconLeadingConstraint = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20)
        iconCenterXConstraint = iconView.centerXAnchor.constraint(equalTo: centerXAnchor)

        iconLeadingConstraint.isActive = true
        iconCenterXConstraint.isActive = false

        // The icon's fixed 36x36 size needs to yield to UIKit's temporary
        // 0-width layout pass (which fires before the parent sidebar gives
        // the button its real width). .defaultHigh holds against any normal-
        // priority sibling but bows to the temp pass without warning.
        let iconW = iconView.widthAnchor.constraint(equalToConstant: 36)
        iconW.priority = .defaultHigh
        let iconH = iconView.heightAnchor.constraint(equalToConstant: 36)
        iconH.priority = .defaultHigh

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 64),

            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconW,
            iconH,

            titleLabel2.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 16),
            titleLabel2.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel2.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16)
        ])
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
            self.selectionBar.alpha = (selected && !self.isCollapsed) ? 1 : 0
        }

        if animated {
            UIView.animate(withDuration: Motion.quick, animations: update)
        } else {
            update()
        }
    }

    func setExpanded(_ expanded: Bool) {
        isCollapsed = !expanded
        titleLabel2.alpha = expanded ? 1 : 0
        iconLeadingConstraint.isActive = expanded
        iconCenterXConstraint.isActive = !expanded
        selectionBar.alpha = (expanded && isItemSelected) ? 1 : 0
        if !isFocused { backgroundColor = .clear }
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                // Glass pill: a translucent gold-tinted highlight, gentle lift.
                self.backgroundColor = AppTheme.accent.withAlphaComponent(0.18)
                self.transform = CGAffineTransform(scaleX: 1.05, y: 1.05)
                self.iconView.tintColor = AppTheme.accentBright
                self.titleLabel2.textColor = .white
            } else {
                self.backgroundColor = .clear
                self.transform = .identity
                self.iconView.tintColor = self.isItemSelected ? .white : self.restingColor
                self.titleLabel2.textColor = self.isItemSelected ? .white : self.restingColor
            }
        }, completion: nil)
    }

    override var canBecomeFocused: Bool { true }
}
