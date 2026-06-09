import UIKit

final class FocusableButton: UIButton {

    private var isPrimary = false
    private var normalBg: UIColor = .clear

    override init(frame: CGRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    func style(title: String, icon: String, isPrimary: Bool) {
        self.isPrimary = isPrimary

        // Modern UIButton.Configuration (contentEdgeInsets was deprecated in
        // tvOS 15 and silently ignored under a configuration).
        var config = UIButton.Configuration.plain()
        config.title = " \(title)"
        config.image = UIImage(systemName: icon,
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 30, bottom: 14, trailing: 30)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(22, weight: .semibold)
            return attr
        }
        configuration = config

        if isPrimary {
            normalBg = .white
            tintColor = .black
            setTitleColor(.black, for: .normal)
        } else {
            normalBg = UIColor.white.withAlphaComponent(0.15)
            tintColor = .white
            setTitleColor(.white, for: .normal)
        }
        backgroundColor = normalBg
        layer.cornerRadius = 14
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
                self.backgroundColor = self.isPrimary ? .white : UIColor.white.withAlphaComponent(0.3)
                self.layer.shadowColor = UIColor.white.cgColor
                self.layer.shadowOpacity = 0.3
                self.layer.shadowRadius = 10
                self.layer.shadowOffset = .zero
            } else {
                self.transform = .identity
                self.backgroundColor = self.normalBg
                self.layer.shadowOpacity = 0
            }
        }, completion: nil)
    }
}
