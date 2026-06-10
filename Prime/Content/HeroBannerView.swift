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
    private let overviewLabel = UILabel()
    private let watchButton = FocusableButton()
    private let detailsButton = FocusableButton()
    private let buttonRow = UIStackView()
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
        cardView.clipsToBounds = true
        cardView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardView)

        // Backdrop image — top-aligned crop
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(imageView)

        // Bottom gradient — a long fade so the hero melts continuously into the
        // page below it (no hard banner edge). Lives on the *card*, not the
        // image: the image is 16:9 and gets clipped by the shorter card, so an
        // image-mapped gradient never reaches its solid stop and leaves a
        // visible seam at the clip edge. Card-mapped, it ends exactly at the
        // card's bottom at full page color.
        let bg = bgColor.cgColor
        let clear = UIColor.clear.cgColor
        bottomGradient.colors = [
            clear,
            UIColor(white: 0.02, alpha: 0.35).cgColor,
            UIColor(white: 0.02, alpha: 0.82).cgColor,
            bg
        ]
        bottomGradient.locations = [0.0, 0.45, 0.74, 1.0]
        cardView.layer.addSublayer(bottomGradient)

        // Left-side scrim — keeps the title/metadata column legible over any
        // backdrop (the cinematic "text always reads" treatment). Sits behind
        // the text and clears by ~55% width so the artwork stays present.
        leftScrim.colors = [
            UIColor(white: 0.01, alpha: 0.85).cgColor,
            UIColor(white: 0.01, alpha: 0.35).cgColor,
            clear
        ]
        leftScrim.locations = [0.0, 0.3, 0.55]
        leftScrim.startPoint = CGPoint(x: 0, y: 0.5)
        leftScrim.endPoint = CGPoint(x: 1, y: 0.5)
        cardView.layer.addSublayer(leftScrim)

        // Movie/show logo
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.clipsToBounds = true
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(logoImageView)

        // Fallback title — large display type with tight tracking
        titleLabel.font = AppTheme.font(76, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.isHidden = true
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowRadius = 14
        titleLabel.layer.shadowOpacity = 0.6
        titleLabel.layer.shadowOffset = CGSize(width: 0, height: 4)
        // Text shadows have no usable shadowPath, so CA would re-derive them
        // from the glyph alpha on every frame of the cycle/cascade animations.
        // Rasterizing caches the label+shadow as one bitmap between changes.
        titleLabel.layer.shouldRasterize = true
        titleLabel.layer.rasterizationScale = UIScreen.main.scale
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(titleLabel)

        // Metadata line — small-caps editorial voice
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(metaLabel)

        // Two-line synopsis — gives the billboard an editorial weight; without
        // it the hero is just a wallpaper with a button.
        overviewLabel.font = AppTheme.font(23)
        overviewLabel.textColor = UIColor(white: 0.78, alpha: 1)
        overviewLabel.numberOfLines = 2
        overviewLabel.layer.shadowColor = UIColor.black.cgColor
        overviewLabel.layer.shadowRadius = 8
        overviewLabel.layer.shadowOpacity = 0.5
        overviewLabel.layer.shadowOffset = CGSize(width: 0, height: 2)
        overviewLabel.layer.shouldRasterize = true
        overviewLabel.layer.rasterizationScale = UIScreen.main.scale
        overviewLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(overviewLabel)

        // Action row — "Play" starts playback immediately; "Details" browses.
        // A play-labelled button that opened a browse page was a small lie.
        watchButton.style(title: "Play", icon: "play.fill", isPrimary: true)
        watchButton.addTarget(self, action: #selector(watchTapped), for: .primaryActionTriggered)

        detailsButton.style(title: "Details", icon: "info.circle", isPrimary: false)
        detailsButton.addTarget(self, action: #selector(detailsTapped), for: .primaryActionTriggered)

        buttonRow.axis = .horizontal
        buttonRow.spacing = 16
        buttonRow.addArrangedSubview(watchButton)
        buttonRow.addArrangedSubview(detailsButton)
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(buttonRow)

        // Page indicators — thin bars, bottom-right
        dotsStack.axis = .horizontal
        dotsStack.spacing = 8
        dotsStack.alignment = .center
        dotsStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(dotsStack)

        heightConstraint = cardView.heightAnchor.constraint(equalToConstant: 620)

        let lead = Layout.screenPadding

        NSLayoutConstraint.activate([
            // Card — edge to edge, full-bleed under the floating rail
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
            logoImageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: lead),
            logoImageView.bottomAnchor.constraint(equalTo: metaLabel.topAnchor, constant: -24),
            logoImageView.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            logoImageView.heightAnchor.constraint(lessThanOrEqualToConstant: 160),

            // Fallback title
            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: lead),
            titleLabel.bottomAnchor.constraint(equalTo: metaLabel.topAnchor, constant: -18),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: cardView.trailingAnchor, constant: -300),

            // Metadata line
            metaLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: lead),
            metaLabel.bottomAnchor.constraint(equalTo: overviewLabel.topAnchor, constant: -14),

            // Synopsis
            overviewLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: lead),
            overviewLabel.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -28),
            overviewLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 860),

            // Action row — sits in the lower third, well clear of the card's
            // bottom edge so the lower ~160pt stays pure fade for the first
            // content row to overlap into.
            buttonRow.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: lead),
            buttonRow.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -190),

            // Page indicators
            dotsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -Layout.trailingPadding),
            dotsStack.centerYAnchor.constraint(equalTo: buttonRow.centerYAnchor)
        ])

        // Scrolling up from the far end of a row below always reaches the
        // hero's buttons, even though they sit at the leading edge.
        cardView.addRowFocusGuide(over: buttonRow, preferring: [watchButton])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bottomGradient.frame = cardView.bounds
        leftScrim.frame = cardView.bounds
        CATransaction.commit()
    }

    // MARK: - Scroll choreography

    /// Tracked so the auto-cycle can pause while the hero is scrolled away.
    private var scrollOffset: CGFloat = 0

    /// The hero scrolls *with* the page — no parallax translation, no alpha
    /// games on the editorial layer. Translating the hero against the scroll
    /// let rows slip over its text at some offsets, and fading the button to
    /// alpha 0 made it unfocusable (the focus engine skips invisible views),
    /// stranding focus below. The only scroll effect left is a gentle dim of
    /// the backdrop image as it recedes; geometry and focusability are fixed.
    func applyScrollEffect(offset y: CGFloat) {
        scrollOffset = y
        imageView.alpha = y > 0 ? max(0.35, 1 - y / 900) : 1
    }

    // MARK: - Data

    func setItems(_ items: [JellyfinItem]) {
        // Home feeds the hero once per arriving row (resume, movies, shows).
        // Identical content must not restart anything, and a grown list must
        // not snap the user back to slide 0 mid-cycle — extend in place.
        let oldIds = self.items.map(\.id)
        let newIds = items.map(\.id)
        guard oldIds != newIds else { return }
        let isExtension = !oldIds.isEmpty && Array(newIds.prefix(oldIds.count)) == oldIds

        self.items = items
        guard !items.isEmpty else {
            isHidden = true
            return
        }

        isHidden = false
        buildDots()
        if isExtension {
            updateDots()        // keep the current slide; just widen the rail
            prefetchNextBackdrop()
        } else {
            showItem(at: 0, animated: false)
        }
        startTimer()
    }

    /// Warms the next slide's backdrop so each 8s cycle lands on a cache hit
    /// instead of paying the network mid-transition.
    private func prefetchNextBackdrop() {
        guard items.count > 1 else { return }
        let next = items[(currentIndex + 1) % items.count]
        let id = next.seriesId ?? next.id
        if let url = JellyfinAPI.shared.imageURL(itemId: id, imageType: "Backdrop", maxWidth: 2560) {
            Task { _ = await ImageLoader.shared.loadImage(from: url) }
        }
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
            let backdropURL = JellyfinAPI.shared.imageURL(itemId: backdropItemId, imageType: "Backdrop", maxWidth: 2560)
                ?? JellyfinAPI.shared.imageURL(itemId: item.id, imageType: "Backdrop", maxWidth: 2560)

            let logoItemId = item.seriesId ?? item.id
            let logoURL = JellyfinAPI.shared.imageURL(itemId: logoItemId, imageType: "Logo", maxWidth: 1000)

            async let backdropResult = ImageLoader.shared.loadImage(from: backdropURL)
            async let logoResult = ImageLoader.shared.loadImage(from: logoURL)

            let backdrop = await backdropResult
            let logo = await logoResult

            guard !Task.isCancelled else { return }

            let applyText = {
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
                self.overviewLabel.text = item.overview
            }

            if animated {
                // The image cross-dissolves on its own plane while the
                // editorial column exits down-fade and cascades back in —
                // a composed billboard change, not a flat dissolve.
                UIView.transition(with: self.imageView, duration: Motion.cinematic,
                                  options: [.transitionCrossDissolve, .allowUserInteraction]) {
                    self.imageView.image = backdrop
                }

                let outgoingTitle: UIView = self.logoImageView.isHidden ? self.titleLabel : self.logoImageView
                let incomingTitle: UIView = (logo != nil) ? self.logoImageView : self.titleLabel
                let outgoing: [UIView] = [outgoingTitle, self.metaLabel, self.overviewLabel]
                UIView.animate(withDuration: 0.22, delay: 0,
                               options: [.curveEaseIn, .allowUserInteraction]) {
                    outgoing.forEach { $0.alpha = 0 }
                } completion: { _ in
                    applyText()
                    Motion.cascade([incomingTitle, self.metaLabel, self.overviewLabel],
                                   distance: 16, stagger: 0.07, delay: 0.1)
                }
            } else {
                self.imageView.image = backdrop
                applyText()
                // First population: the billboard composes itself — image
                // fades up from black while the editorial column cascades in.
                // The app opens like a film, not a form.
                if !self.didEntrance {
                    self.didEntrance = true
                    self.imageView.alpha = 0
                    UIView.animate(withDuration: 1.0, delay: 0,
                                   options: [.curveEaseOut, .allowUserInteraction]) {
                        self.imageView.alpha = 1
                    }
                    let titleView: UIView = self.logoImageView.isHidden ? self.titleLabel : self.logoImageView
                    Motion.cascade([titleView, self.metaLabel, self.overviewLabel],
                                   distance: 24, stagger: 0.09, delay: 0.25)
                }
            }
            self.startKenBurns()
            self.prefetchNextBackdrop()
        }
    }

    /// One-shot flag for the boot entrance animation.
    private var didEntrance = false

    /// True when this view or any ancestor is hidden / detached — i.e. the
    /// user can't currently see the hero.
    private var isObscured: Bool {
        var current: UIView? = self
        while let v = current {
            if v.isHidden { return true }
            current = v.superview
        }
        return window == nil
    }

    /// Slow push-in on the backdrop for the duration of the slide's dwell —
    /// the billboard breathes instead of sitting frozen.
    private func startKenBurns() {
        imageView.layer.removeAnimation(forKey: "kenburns")
        let zoom = CABasicAnimation(keyPath: "transform.scale")
        zoom.fromValue = 1.0
        zoom.toValue = 1.06
        zoom.duration = 9.5
        zoom.timingFunction = CAMediaTimingFunction(name: .easeOut)
        zoom.fillMode = .forwards
        zoom.isRemovedOnCompletion = false
        imageView.layer.add(zoom, forKey: "kenburns")
    }

    /// Builds "2008 · TV-MA · DRAMA" as a tracked small-caps editorial line.
    private static func metaText(for item: JellyfinItem) -> NSAttributedString {
        var parts: [String] = []
        if let year = item.productionYear { parts.append("\(year)") }
        if let rating = item.officialRating { parts.append(rating) }
        if let genres = item.genres?.prefix(2), !genres.isEmpty {
            parts.append(contentsOf: genres)
        }
        let result = NSMutableAttributedString()
        for (i, part) in parts.enumerated() {
            if i > 0 {
                result.append(NSAttributedString(string: "  ·  ", attributes: [
                    .foregroundColor: UIColor(white: 1, alpha: 0.35),
                    .font: AppTheme.font(19, weight: .semibold)
                ]))
            }
            result.append(NSAttributedString(string: part.uppercased(), attributes: [
                .foregroundColor: UIColor(white: 0.85, alpha: 1),
                .font: AppTheme.font(19, weight: .semibold),
                .kern: 2.2
            ]))
        }
        return result
    }

    // MARK: - Actions

    @objc private func watchTapped() {
        guard currentIndex < items.count else { return }
        delegate?.heroBannerDidRequestPlay(items[currentIndex])
    }

    @objc private func detailsTapped() {
        guard currentIndex < items.count else { return }
        delegate?.heroBannerDidSelectItem(items[currentIndex])
    }

    // MARK: - Timer

    private func startTimer() {
        cycleTimer?.invalidate()
        guard items.count > 1 else { return }

        cycleTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Don't swap the hero out from under a user who's focused on it,
            // don't churn while scrolled away down the page, and never animate
            // while the page is hidden behind a detail view — a mid-flight
            // crossfade surfacing on return reads as the header glitching.
            guard !self.containsFocusedView, self.scrollOffset < 200, !self.isObscured else { return }
            let next = (self.currentIndex + 1) % self.items.count
            self.showItem(at: next, animated: true)
        }
    }

    /// No window, no timer — a detached hero must not keep waking the run
    /// loop every 8 seconds. (While merely hidden in a kept-alive page, the
    /// `isObscured` guard in the tick already makes it a no-op.)
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            cycleTimer?.invalidate()
            cycleTimer = nil
        } else if cycleTimer == nil, items.count > 1 {
            startTimer()
        }
    }

    // Route focus straight to the Watch button so the hero is actionable.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        isHidden ? [] : [watchButton]
    }

    // MARK: - Page Indicators

    private func buildDots() {
        dotsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        for i in 0..<items.count {
            let dot = UIView()
            dot.layer.cornerRadius = 1.5
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = .white
            dot.alpha = i == 0 ? 1.0 : 0.3

            let width: CGFloat = i == 0 ? 26 : 9
            dot.widthAnchor.constraint(equalToConstant: width).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 3).isActive = true

            dotsStack.addArrangedSubview(dot)
        }
    }

    private func updateDots() {
        for (i, dot) in dotsStack.arrangedSubviews.enumerated() {
            let isActive = i == currentIndex

            UIView.animate(withDuration: 0.3) {
                dot.alpha = isActive ? 1.0 : 0.3
            }

            for constraint in dot.constraints where constraint.firstAttribute == .width {
                constraint.constant = isActive ? 26 : 9
            }
        }

        UIView.animate(withDuration: 0.3) {
            self.dotsStack.layoutIfNeeded()
        }
    }
}
