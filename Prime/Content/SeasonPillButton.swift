import UIKit

final class SeasonPillButton: UIButton {

    let season: JellyfinItem?

    init(season: JellyfinItem) {
        self.season = season
        super.init(frame: .zero)

        // Modern configuration — contentEdgeInsets was deprecated in tvOS 15.
        var config = UIButton.Configuration.plain()
        config.title = season.name
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 26, bottom: 10, trailing: 26)
        configuration = config
        layer.cornerCurve = .continuous

        setSelectedState(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    private var isSelectedSeason = false

    func setSelectedState(_ selected: Bool) {
        isSelectedSeason = selected
        applyStyle()
    }

    /// Quiet hairline ghosts at rest; the chosen season is solid white. Focus
    /// lights up whichever pill the engine is on.
    private func applyStyle() {
        let weight: AppTheme.FontWeight = isSelectedSeason ? .bold : .medium
        let fg: UIColor = (isSelectedSeason || isFocused) ? .black : UIColor(white: 0.72, alpha: 1)
        configuration?.attributedTitle = AttributedString(
            season?.name ?? "",
            attributes: AttributeContainer([
                .font: AppTheme.font(22, weight: weight),
                .foregroundColor: fg
            ])
        )
        if isSelectedSeason || isFocused {
            backgroundColor = .white
            layer.borderWidth = 0
        } else {
            backgroundColor = .clear
            layer.borderWidth = 1
            layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            self.transform = self.isFocused ? CGAffineTransform(scaleX: 1.07, y: 1.07) : .identity
            self.applyStyle()
        }, completion: nil)
    }
}

// MARK: - Episode Row View (focusable)

