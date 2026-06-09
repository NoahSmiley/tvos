import UIKit


final class HeroBannerView: UIView {

    weak var delegate: HeroBannerDelegate?

    private let cardView = UIView()
    private let imageView = UIImageView()
    private let bottomGradient = CAGradientLayer()
    private let leftScrim = CAGradientLayer()
    private let logoImageView = UIImageView()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let watchButton = FocusableButton()
    private let dotsStack = UIStackView()

    private var items: [JellyfinItem] = []
    private var currentIndex = 0
    private var cycleTimer: Timer?
    private var loadTask: Task<Void, Never>?
    private var heightConstraint: NSLayoutConstraint!

    /// Sets the hero's height (driven from Home as a fraction of screen height
    /// so the hero feels immersive on any tvOS resolution).
    func setHeight(_ height: CGFloat) {
        heightConstraint.constant = height
    }

    // Card width drives height via 16:9 aspect ratio
    private let bgColor = AppTheme.background

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        cycleTimer?.invalidate()
    }

    // MARK: - Setup

    private func setupViews() {
        // Card container with rounded corners
        cardView.layer.cornerRadius = 0
        cardView.clipsToBounds = true
        cardView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardView)

        // Backdrop image — top-aligned crop
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(imageView)

        // Bottom gradient — a long fade so the hero melts continuously into the
        // page below it (no hard banner edge). Ends fully at the page color.
        let bg = bgColor.cgColor
        let clear = UIColor.clear.cgColor
        bottomGradient.colors = [
            clear,
            UIColor(white: 0.02, alpha: 0.4).cgColor,
            UIColor(white: 0.02, alpha: 0.85).cgColor,
            bg
        ]
        bottomGradient.locations = [0.0, 0.5, 0.78, 1.0]
        imageView.layer.addSublayer(bottomGradient)

        // Left-side scrim — guarantees the title/metadata column stays legible
        // over any backdrop (the cinematic "text always reads" treatment).
        leftScrim.colors = [
            UIColor(white: 0.02, alpha: 0.85).cgColor,
            UIColor(white: 0.02, alpha: 0.35).cgColor,
            clear
        ]
        leftScrim.locations = [0.0, 0.35, 0.7]
        leftScrim.startPoint = CGPoint(x: 0, y: 0.5)
        leftScrim.endPoint = CGPoint(x: 1, y: 0.5)
        imageView.layer.addSublayer(leftScrim)

        // Movie/show logo
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.clipsToBounds = true
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(logoImageView)

        // Fallback title
        titleLabel.font = AppTheme.font(66, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.isHidden = true
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowRadius = 12
        titleLabel.layer.shadowOpacity = 0.6
        titleLabel.layer.shadowOffset = CGSize(width: 0, height: 4)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(titleLabel)

        // Metadata line (year · rating · genres) — small caps feel, gold accent
        metaLabel.font = AppTheme.font(21, weight: .semibold)
        metaLabel.textColor = UIColor(white: 0.85, alpha: 1)
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(metaLabel)

        // Watch Now button — FocusableButton for the strong, consistent focus
        // treatment used across the app.
        watchButton.style(title: "Watch Now", icon: "play.fill", isPrimary: true)
        watchButton.addTarget(self, action: #selector(watchTapped), for: .primaryActionTriggered)
        watchButton.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(watchButton)

        // Page dots
        dotsStack.axis = .horizontal
        dotsStack.spacing = 6
        dotsStack.alignment = .center
        dotsStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(dotsStack)

        heightConstraint = cardView.heightAnchor.constraint(equalToConstant: 620)

        NSLayoutConstraint.activate([
            // Card — edge to edge, taller for a cinematic feel
            cardView.topAnchor.constraint(equalTo: topAnchor),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightConstraint,
            bottomAnchor.constraint(equalTo: cardView.bottomAnchor),

            // Image pinned to top, extends below card — card clips the bottom
            imageView.topAnchor.constraint(equalTo: cardView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            imageView.heightAnchor.constraint(equalTo: cardView.widthAnchor, multiplier: 9.0 / 16.0),

            // Logo
            logoImageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Layout.gutter),
            logoImageView.bottomAnchor.constraint(equalTo: metaLabel.topAnchor, constant: -22),
            logoImageView.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            logoImageView.heightAnchor.constraint(lessThanOrEqualToConstant: 150),

            // Fallback title
            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Layout.gutter),
            titleLabel.bottomAnchor.constraint(equalTo: metaLabel.topAnchor, constant: -16),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: cardView.trailingAnchor, constant: -300),

            // Metadata line
            metaLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Layout.gutter),
            metaLabel.bottomAnchor.constraint(equalTo: watchButton.topAnchor, constant: -18),

            // Watch button — sits in the lower third, well clear of the card's
            // bottom edge so the lower ~160pt stays pure fade for the first
            // content row to overlap into.
            watchButton.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Layout.gutter),
            watchButton.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -190),

            // Page dots
            dotsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -Layout.gutter),
            dotsStack.centerYAnchor.constraint(equalTo: watchButton.centerYAnchor)
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bottomGradient.frame = imageView.bounds
        leftScrim.frame = imageView.bounds
    }

    // MARK: - Data

    func setItems(_ items: [JellyfinItem]) {
        self.items = items
        guard !items.isEmpty else {
            isHidden = true
            return
        }

        isHidden = false
        buildDots()
        showItem(at: 0, animated: false)
        startTimer()
    }

    // MARK: - Display

    private func showItem(at index: Int, animated: Bool) {
        guard index < items.count else { return }
        currentIndex = index
        let item = items[index]

        updateDots()

        loadTask?.cancel()
        loadTask = Task {
            let backdropItemId = item.seriesId ?? item.id
            let backdropURL = JellyfinAPI.shared.imageURL(itemId: backdropItemId, imageType: "Backdrop", maxWidth: 1920)
                ?? JellyfinAPI.shared.imageURL(itemId: item.id, imageType: "Backdrop", maxWidth: 1920)

            let logoItemId = item.seriesId ?? item.id
            let logoURL = JellyfinAPI.shared.imageURL(itemId: logoItemId, imageType: "Logo", maxWidth: 1000)

            async let backdropResult = ImageLoader.shared.loadImage(from: backdropURL)
            async let logoResult = ImageLoader.shared.loadImage(from: logoURL)

            let backdrop = await backdropResult
            let logo = await logoResult

            guard !Task.isCancelled else { return }

            let applyChanges = {
                self.imageView.image = backdrop

                if let logo {
                    self.logoImageView.image = logo
                    self.logoImageView.isHidden = false
                    self.titleLabel.isHidden = true
                } else {
                    self.logoImageView.isHidden = true
                    self.titleLabel.text = item.seriesName ?? item.name
                    self.titleLabel.isHidden = false
                }
                self.metaLabel.attributedText = Self.metaText(for: item)
            }

            if animated {
                UIView.transition(with: self.cardView, duration: Motion.cinematic, options: .transitionCrossDissolve) {
                    applyChanges()
                }
            } else {
                applyChanges()
            }
        }
    }

    /// Builds "2008 · TV-MA · Drama · Crime" with gold dot separators.
    private static func metaText(for item: JellyfinItem) -> NSAttributedString {
        var parts: [String] = []
        if let year = item.productionYear { parts.append("\(year)") }
        if let rating = item.officialRating { parts.append(rating) }
        if let genres = item.genres?.prefix(2), !genres.isEmpty {
            parts.append(genres.joined(separator: " · "))
        }
        let result = NSMutableAttributedString()
        for (i, part) in parts.enumerated() {
            if i > 0 {
                // Smaller, gold, slightly raised bullet — a refined separator,
                // not same-size text dots.
                result.append(NSAttributedString(string: "  •  ", attributes: [
                    .foregroundColor: AppTheme.accent,
                    .font: AppTheme.font(14, weight: .bold)
                ]))
            }
            result.append(NSAttributedString(string: part, attributes: [
                .foregroundColor: UIColor(white: 0.92, alpha: 1),
                .font: AppTheme.font(22, weight: .semibold),
                .kern: 0.3
            ]))
        }
        return result
    }

    // MARK: - Actions

    @objc private func watchTapped() {
        guard currentIndex < items.count else { return }
        delegate?.heroBannerDidSelectItem(items[currentIndex])
    }

    // MARK: - Timer

    private func startTimer() {
        cycleTimer?.invalidate()
        guard items.count > 1 else { return }

        cycleTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Don't swap the hero out from under a user who's focused on it.
            guard !self.containsFocusedView else { return }
            let next = (self.currentIndex + 1) % self.items.count
            self.showItem(at: next, animated: true)
        }
    }

    // Route focus straight to the Watch button so the hero is actionable.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        isHidden ? [] : [watchButton]
    }

    // MARK: - Page Dots

    private func buildDots() {
        dotsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        for i in 0..<items.count {
            let dot = UIView()
            dot.layer.cornerRadius = 2
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = .white
            dot.alpha = i == 0 ? 1.0 : 0.35

            let width: CGFloat = i == 0 ? 28 : 10
            dot.widthAnchor.constraint(equalToConstant: width).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 4).isActive = true

            dotsStack.addArrangedSubview(dot)
        }
    }

    private func updateDots() {
        for (i, dot) in dotsStack.arrangedSubviews.enumerated() {
            let isActive = i == currentIndex

            UIView.animate(withDuration: 0.3) {
                dot.alpha = isActive ? 1.0 : 0.35
            }

            for constraint in dot.constraints where constraint.firstAttribute == .width {
                constraint.constant = isActive ? 28 : 10
            }
        }

        UIView.animate(withDuration: 0.3) {
            self.dotsStack.layoutIfNeeded()
        }
    }
}
