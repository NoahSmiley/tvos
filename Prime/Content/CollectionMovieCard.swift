import UIKit

final class CollectionMovieCard: UIButton {

    var onSelect: (() -> Void)?
    private let posterImageView = UIImageView()
    private var loadTask: Task<Void, Never>?

    init(item: JellyfinItem) {
        super.init(frame: .zero)

        // Rounding lives on the image view; the button layer stays unclipped
        // so the focus shadow can actually render (a shadow on a clipped
        // layer is silently cut away).
        clipsToBounds = false

        posterImageView.contentMode = .scaleAspectFill
        posterImageView.layer.cornerRadius = 12
        posterImageView.layer.cornerCurve = .continuous
        posterImageView.clipsToBounds = true
        posterImageView.backgroundColor = UIColor(white: 0.12, alpha: 1)
        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(posterImageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 400),
            heightAnchor.constraint(equalToConstant: 600),
            posterImageView.topAnchor.constraint(equalTo: topAnchor),
            posterImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            posterImageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            posterImageView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        // Load poster — custom (poster library) first, server artwork after.
        if let custom = PosterCacheManager.shared.cachedPoster(for: item) {
            posterImageView.image = custom
        } else {
            loadTask = Task {
                var image = await PosterCacheManager.shared.resolvePoster(for: item)
                if image == nil {
                    image = await ImageLoader.shared.loadImage(from: JellyfinAPI.shared.imageURL(itemId: item.id, imageType: "Primary", maxWidth: 800) ?? item.bestPosterURL)
                }
                if !Task.isCancelled { posterImageView.image = image }
            }
        }

        addTarget(self, action: #selector(tapped), for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped() { onSelect?() }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
                // Explicit path — without one CA re-derives the shadow from
                // the alpha channel every frame of the focus animation.
                self.layer.shadowPath = UIBezierPath(roundedRect: self.bounds, cornerRadius: 12).cgPath
                self.layer.shadowColor = UIColor.white.cgColor
                self.layer.shadowOpacity = 0.3
                self.layer.shadowRadius = 20
                self.layer.shadowOffset = .zero
            } else {
                self.transform = .identity
                self.layer.shadowOpacity = 0
            }
        }, completion: nil)
    }
}
