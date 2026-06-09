import UIKit

/// Capsule action button. Resting state is translucent dark glass over the
/// artwork; focus turns it solid white with black content — the native tvOS
/// "lights up" behavior every premium app shares. `isPrimary` only biases the
/// resting brightness so the primary action reads first in a button row.
final class FocusableButton: UIButton {

    private var isPrimary = false
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .dark))

    private var restingBg: UIColor {
        UIColor.white.withAlphaComponent(isPrimary ? 0.18 : 0.10)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    func style(title: String, icon: String, isPrimary: Bool) {
        self.isPrimary = isPrimary

        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: icon,
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
        config.imagePadding = 12
        config.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 34, bottom: 16, trailing: 34)
        configuration = config

        configurationUpdateHandler = { button in
            guard var config = button.configuration else { return }
            let fg: UIColor = button.isFocused ? .black : .white
            config.baseForegroundColor = fg
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
                var attr = attr
                attr.font = AppTheme.font(22, weight: .semibold)
                attr.foregroundColor = fg
                return attr
            }
            button.configuration = config
        }

        // Glass backing so the resting button picks up the artwork behind it.
        blurView.isUserInteractionEnabled = false
        insertSubview(blurView, at: 0)

        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = AppTheme.hairline.cgColor
        clipsToBounds = true
        backgroundColor = restingBg
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blurView.frame = bounds
        layer.cornerRadius = bounds.height / 2
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        setNeedsUpdateConfiguration()
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                self.backgroundColor = .white
                self.blurView.alpha = 0
                self.layer.borderColor = UIColor.clear.cgColor
            } else {
                self.transform = .identity
                self.backgroundColor = self.restingBg
                self.blurView.alpha = 1
                self.layer.borderColor = AppTheme.hairline.cgColor
            }
        }, completion: nil)
    }
}
