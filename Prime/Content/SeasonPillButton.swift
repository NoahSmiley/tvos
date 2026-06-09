import UIKit

final class SeasonPillButton: UIButton {

    let season: JellyfinItem?

    init(season: JellyfinItem) {
        self.season = season
        super.init(frame: .zero)

        // Modern configuration — contentEdgeInsets was deprecated in tvOS 15.
        var config = UIButton.Configuration.plain()
        config.title = season.name
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 24, bottom: 10, trailing: 24)
        configuration = config
        layer.cornerRadius = 22

        setSelectedState(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSelectedState(_ selected: Bool) {
        let weight: AppTheme.FontWeight = selected ? .bold : .medium
        let fg: UIColor = selected ? .black : UIColor(white: 0.75, alpha: 1)
        configuration?.attributedTitle = AttributedString(
            season?.name ?? "",
            attributes: AttributeContainer([
                .font: AppTheme.font(22, weight: weight),
                .foregroundColor: fg
            ])
        )
        if selected {
            backgroundColor = .white
            layer.borderWidth = 0
        } else {
            backgroundColor = UIColor.white.withAlphaComponent(0.15)
            layer.borderWidth = 1
            layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
            } else {
                self.transform = .identity
            }
        }, completion: nil)
    }
}

// MARK: - Episode Row View (focusable)

