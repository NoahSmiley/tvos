import UIKit

final class MediaCardCell: UICollectionViewCell {

    private let posterImageView = UIImageView()
    private let progressBar = UIView()
    private let progressFill = UIView()
    private var progressWidthConstraint: NSLayoutConstraint?

    /// Title that fades in *below* the poster only while focused — keeps the
    /// poster art clean, surfaces the name contextually (the Apple TV pattern).
    private let titleLabel = UILabel()
    /// "4K" / "HD" quality chip pinned top-right of the poster.
    private let badgeLabel = PaddedLabel()
    /// Crown pinned top-left — this is the user's one favorite movie/show.
    private let crownBadge = UIImageView()

    private var loadTask: Task<Void, Never>?
    private var currentItem: JellyfinItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        setupLongPress()
        // Every live cell tracks the crown itself. Cells just outside the
        // visible bounds stay alive without being reconfigured (the grid
        // doesn't clip), so container-level refreshes left stale crowns when
        // the crown moved — scroll back and two titles wore it.
        crownObserver = NotificationCenter.default.addObserver(
            forName: .favoritePickChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, let item = self.currentItem else { return }
            self.crownBadge.isHidden = !FavoritePicks.isFavorite(item)
        }
    }

    private var crownObserver: NSObjectProtocol?

    deinit {
        if let crownObserver {
            NotificationCenter.default.removeObserver(crownObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The rounded poster container. Separate from contentView so the
    /// focus-revealed title can sit *below* it without being clipped.
    private let posterContainer = UIView()

    private func setupViews() {
        clipsToBounds = false
        contentView.clipsToBounds = false

        posterContainer.layer.cornerRadius = Layout.cornerRadius
        posterContainer.layer.cornerCurve = .continuous
        posterContainer.clipsToBounds = true
        posterContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(posterContainer)

        posterImageView.contentMode = .scaleAspectFill
        posterImageView.clipsToBounds = true
        posterImageView.backgroundColor = AppTheme.Elevation.low
        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterContainer.addSubview(posterImageView)

        progressBar.backgroundColor = UIColor(white: 0.3, alpha: 0.6)
        progressBar.layer.cornerRadius = 2
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.isHidden = true
        posterContainer.addSubview(progressBar)

        progressFill.backgroundColor = AppTheme.textActive
        progressFill.layer.cornerRadius = 2
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressBar.addSubview(progressFill)

        // Quality badge (4K / HD) — dark glass chip with a hairline edge
        badgeLabel.font = AppTheme.font(15, weight: .bold)
        badgeLabel.textColor = UIColor(white: 1, alpha: 0.92)
        badgeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        badgeLabel.layer.cornerRadius = 6
        badgeLabel.layer.borderWidth = 1
        badgeLabel.layer.borderColor = AppTheme.hairline.cgColor
        badgeLabel.clipsToBounds = true
        badgeLabel.textInsets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
        badgeLabel.isHidden = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        posterContainer.addSubview(badgeLabel)

        // Crown badge — dark glass chip, React-blue crown
        crownBadge.image = UIImage(
            systemName: "crown.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        crownBadge.tintColor = AppTheme.accent
        crownBadge.contentMode = .center
        crownBadge.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        crownBadge.layer.cornerRadius = 6
        crownBadge.layer.borderWidth = 1
        crownBadge.layer.borderColor = AppTheme.hairline.cgColor
        crownBadge.clipsToBounds = true
        crownBadge.isHidden = true
        crownBadge.translatesAutoresizingMaskIntoConstraints = false
        posterContainer.addSubview(crownBadge)

        // Title revealed on focus, below the poster
        titleLabel.font = AppTheme.font(20, weight: .medium)
        titleLabel.textColor = AppTheme.text
        titleLabel.numberOfLines = 1
        titleLabel.alpha = 0
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(titleLabel)

        let progressWidth = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = progressWidth

        NSLayoutConstraint.activate([
            posterContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            posterContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            posterContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            // Movie-poster 2:3 — explicit so the cell never relies on the
            // focus-title's inequality to resolve its height.
            posterContainer.heightAnchor.constraint(equalTo: posterContainer.widthAnchor, multiplier: 1.5),

            posterImageView.topAnchor.constraint(equalTo: posterContainer.topAnchor),
            posterImageView.leadingAnchor.constraint(equalTo: posterContainer.leadingAnchor),
            posterImageView.trailingAnchor.constraint(equalTo: posterContainer.trailingAnchor),
            posterImageView.bottomAnchor.constraint(equalTo: posterContainer.bottomAnchor),

            badgeLabel.topAnchor.constraint(equalTo: posterContainer.topAnchor, constant: 10),
            badgeLabel.trailingAnchor.constraint(equalTo: posterContainer.trailingAnchor, constant: -10),

            crownBadge.topAnchor.constraint(equalTo: posterContainer.topAnchor, constant: 10),
            crownBadge.leadingAnchor.constraint(equalTo: posterContainer.leadingAnchor, constant: 10),
            crownBadge.widthAnchor.constraint(equalToConstant: 36),
            crownBadge.heightAnchor.constraint(equalToConstant: 28),

            progressBar.bottomAnchor.constraint(equalTo: posterContainer.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: posterContainer.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: posterContainer.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 4),

            progressFill.topAnchor.constraint(equalTo: progressBar.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressBar.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressBar.bottomAnchor),
            progressWidth,

            titleLabel.topAnchor.constraint(equalTo: posterContainer.bottomAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor)
        ])
    }

    private func setupLongPress() {
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.5
        addGestureRecognizer(longPress)
    }

    func configure(with item: JellyfinItem) {
        currentItem = item

        titleLabel.text = item.seriesName ?? item.name

        if let badge = item.qualityBadge {
            badgeLabel.text = badge
            badgeLabel.isHidden = false
        } else {
            badgeLabel.isHidden = true
        }

        crownBadge.isHidden = !FavoritePicks.isFavorite(item)

        if let percentage = item.userData?.playedPercentage, percentage > 0 {
            progressBar.isHidden = false
            progressFraction = CGFloat(percentage / 100.0)
            setNeedsLayout()
        } else {
            progressBar.isHidden = true
            progressFraction = 0
        }

        loadTask?.cancel()
        posterImageView.image = nil

        // Check for custom poster first
        if let customPoster = PosterCacheManager.shared.selectedPoster(for: item) {
            posterImageView.image = customPoster
            return
        }

        loadTask = Task { [weak self] in
            let start = CACurrentMediaTime()
            let image = await ImageLoader.shared.loadImage(from: item.bestPosterURL)
            guard let self, !Task.isCancelled else { return }
            self.posterImageView.setImage(image, loadedIn: CACurrentMediaTime() - start)
            guard let image else { return }
            // The pixel walk decodes the bitmap — keep it off the main actor.
            let color = await Task.detached(priority: .utility) { image.dominantColor }.value
            guard !Task.isCancelled else { return }
            self.ambientColor = color
            // If we became focused before the image finished, push the ambient
            // tint now that we know the color.
            if self.isFocused, let color {
                AmbientBackground.shared.apply(color)
            }
        }
    }

    /// Progress fill driven from layout, never from a forced synchronous
    /// layout pass inside configure (a scroll-path hitch).
    private var progressFraction: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        progressWidthConstraint?.constant = posterContainer.bounds.width * progressFraction
    }

    /// Dominant poster color, surfaced for the app's ambient-background bleed.
    private(set) var ambientColor: UIColor?

    /// The artwork view the detail-page zoom transition launches from.
    var zoomSourceView: UIView { posterContainer }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        posterImageView.image = nil
        progressBar.isHidden = true
        badgeLabel.isHidden = true
        crownBadge.isHidden = true
        titleLabel.alpha = 0
        titleLabel.text = nil
        currentItem = nil
        removeFocusParallax()
    }

    // MARK: - Long Press → Crown

    /// Hold select on a poster to crown it as the user's one favorite movie
    /// or show (crowning another title moves the crown). Hold again to
    /// uncrown.
    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let item = currentItem,
              FavoritePicks.canCrown(item) else { return }

        let nowFavorite = FavoritePicks.toggle(item)
        crownBadge.isHidden = !nowFavorite
        guard nowFavorite else { return }

        // The crown lands with a pop.
        crownBadge.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
        UIView.animate(withDuration: 0.5, delay: 0,
                       usingSpringWithDamping: 0.55, initialSpringVelocity: 0.8,
                       options: [.allowUserInteraction]) {
            self.crownBadge.transform = .identity
        }
    }

    private func showPosterPicker(for item: JellyfinItem) {
        guard let viewController = findViewController() else { return }

        let picker = PosterPickerViewController(item: item)
        picker.onPosterSelected = { [weak self] in
            self?.configure(with: item)
        }
        viewController.present(picker, animated: true)
    }

    private func findViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController { return vc }
            responder = next
        }
        return nil
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                // Deep layered shadow + revealed title ride the system curve;
                // the scale itself runs on the focus spring below for life.
                Shadow.lifted.apply(to: self.posterContainer.layer)
                self.titleLabel.alpha = 1
                self.titleLabel.textColor = .white
            } else {
                self.posterContainer.layer.shadowOpacity = 0
                self.titleLabel.alpha = 0
                self.titleLabel.textColor = AppTheme.text
            }
        }, completion: nil)

        // Float forward with a slight overshoot — the pop that makes focus
        // feel physical. No colored ring; scale, shadow, tilt and sheen carry
        // the state the way the native top-shelf treatment does.
        Motion.focusSpring {
            self.transform = self.isFocused
                ? CGAffineTransform(scaleX: 1.12, y: 1.12)
                : .identity
        }

        if isFocused {
            // Remote-driven tilt + specular sweep across the art.
            addFocusParallax(translation: 8, rotation: 0.018, specularIn: posterContainer)
            // Bleed the focused poster's color into the app background.
            if let color = ambientColor {
                AmbientBackground.shared.apply(color)
            }
        } else {
            removeFocusParallax()
        }
    }
}

// MARK: - Padded Label (for badges)

/// A UILabel with internal text insets — used for the quality badge chip.
final class PaddedLabel: UILabel {
    var textInsets: UIEdgeInsets = .zero { didSet { setNeedsDisplay() } }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: textInsets))
    }

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(width: base.width + textInsets.left + textInsets.right,
                      height: base.height + textInsets.top + textInsets.bottom)
    }
}

// MARK: - Poster Picker VC

