import UIKit

/// A designed empty / error state: SF Symbol, title, message, and an optional
/// focusable action button. Replaces bare gray labels so failure and empty
/// screens are never dead-ends — they explain what happened and offer a way out.
final class EmptyStateView: UIView {

    private let action: (() -> Void)?
    private let button = FocusableButton()

    init(icon: String,
         title: String,
         message: String,
         actionTitle: String? = nil,
         action: (() -> Void)? = nil) {
        self.action = action
        super.init(frame: .zero)
        build(icon: icon, title: title, message: message, actionTitle: actionTitle)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build(icon: String, title: String, message: String, actionTitle: String?) {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.tintColor = AppTheme.textMuted
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 64, weight: .regular)
        stack.addArrangedSubview(iconView)
        stack.setCustomSpacing(24, after: iconView)

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = AppTheme.font(34, weight: .bold)
        titleLabel.textColor = AppTheme.textActive
        titleLabel.textAlignment = .center
        stack.addArrangedSubview(titleLabel)

        let messageLabel = UILabel()
        messageLabel.text = message
        messageLabel.font = AppTheme.font(22)
        messageLabel.textColor = AppTheme.textMuted
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        stack.addArrangedSubview(messageLabel)

        if let actionTitle {
            button.style(title: actionTitle, icon: "arrow.clockwise", isPrimary: true)
            button.addTarget(self, action: #selector(actionTapped), for: .primaryActionTriggered)
            stack.setCustomSpacing(28, after: messageLabel)
            stack.addArrangedSubview(button)
        }

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 80),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -80),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 700),
            messageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 640)
        ])
    }

    @objc private func actionTapped() { action?() }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        action != nil ? [button] : []
    }
}
