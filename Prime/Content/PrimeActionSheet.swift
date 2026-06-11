import UIKit

/// The app's action sheet — replaces UIAlertController everywhere. A dark
/// card over a dimmed backdrop, brand-styled rows with proper focus
/// inversion (white pill, dark text), destructive rows in red. Menu/back
/// dismisses; selecting a row runs its handler after dismissal.
final class PrimeActionSheet: UIViewController {

    struct Action {
        enum Style { case normal, destructive, muted }
        let title: String
        let style: Style
        let handler: (() -> Void)?

        init(_ title: String, style: Style = .normal, handler: (() -> Void)? = nil) {
            self.title = title
            self.style = style
            self.handler = handler
        }
    }

    private let sheetTitle: String
    private let message: String?
    private let actions: [Action]
    private let card = UIView()

    init(title: String, message: String? = nil, actions: [Action]) {
        self.sheetTitle = title
        self.message = message
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.72)

        card.backgroundColor = UIColor(white: 0.09, alpha: 1)
        card.layer.cornerRadius = 24
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor(white: 1, alpha: 0.08).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let titleLabel = UILabel()
        titleLabel.text = sheetTitle
        titleLabel.font = AppTheme.font(30, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        stack.addArrangedSubview(titleLabel)
        stack.setCustomSpacing(message == nil ? 24 : 8, after: titleLabel)

        if let message {
            let messageLabel = UILabel()
            messageLabel.text = message
            messageLabel.font = AppTheme.font(20)
            messageLabel.textColor = UIColor(white: 0.55, alpha: 1)
            messageLabel.numberOfLines = 4
            stack.addArrangedSubview(messageLabel)
            stack.setCustomSpacing(24, after: messageLabel)
        }

        for action in actions {
            stack.addArrangedSubview(row(for: action))
        }

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 760),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 40),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 40),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -40),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -40)
        ])
    }

    private func row(for action: Action) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 24, bottom: 16, trailing: 24)
        config.background.cornerRadius = 14
        let button = UIButton(configuration: config)
        button.contentHorizontalAlignment = .center
        button.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            let focused = btn.isFocused
            let textColor: UIColor
            switch action.style {
            case .destructive: textColor = focused ? UIColor(red: 0.8, green: 0.1, blue: 0.12, alpha: 1) : AppTheme.liveRed
            case .muted: textColor = focused ? .black : UIColor(white: 0.55, alpha: 1)
            case .normal: textColor = focused ? .black : .white
            }
            c.attributedTitle = AttributedString(NSAttributedString(string: action.title, attributes: [
                .font: AppTheme.font(24, weight: .semibold),
                .foregroundColor: textColor
            ]))
            c.background.backgroundColor = focused ? .white : UIColor(white: 1, alpha: 0.06)
            btn.configuration = c
            btn.transform = focused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
        button.addAction(UIAction { [weak self] _ in
            self?.dismiss(animated: true) { action.handler?() }
        }, for: .primaryActionTriggered)
        return button
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            dismiss(animated: true)
            return
        }
        super.pressesBegan(presses, with: event)
    }
}

extension UIViewController {
    /// One call replaces UIAlertController — same shape, our design.
    func presentPrimeSheet(title: String, message: String? = nil, actions: [PrimeActionSheet.Action]) {
        present(PrimeActionSheet(title: title, message: message, actions: actions), animated: true)
    }
}
