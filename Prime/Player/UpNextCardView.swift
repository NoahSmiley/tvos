import UIKit

/// "Up Next" auto-play card shown during the credits of an episode — thumbnail,
/// title, and a countdown ring that auto-advances to the next episode, the way
/// Netflix/Disney+ do it. Focusable so the user can play immediately, and the
/// countdown can be cancelled by navigating away.
final class UpNextCardView: UIView {

    /// Fired when the user selects the card or the countdown reaches zero.
    var onPlay: (() -> Void)?

    private let thumbnail = UIImageView()
    private let upNextLabel = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let playButton = FocusableButton()
    private let ringLayer = CAShapeLayer()
    private let ringTrack = CAShapeLayer()

    private var remaining = 12
    private var timer: Timer?
    private var loadTask: Task<Void, Never>?

    init(episode: JellyfinItem) {
        super.init(frame: .zero)
        build(episode: episode)
        loadThumb(for: episode)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Applied here, not in build(): Shadow.apply only sets an explicit
        // shadowPath when bounds are non-zero, and a pathless radius-44
        // shadow re-renders from alpha every frame of the slide-in.
        Shadow.deep.apply(to: layer)
    }

    deinit {
        timer?.invalidate()
        loadTask?.cancel()
    }

    private let glass = GlassView(style: .overlay, cornerRadius: 18)

    private func build(episode: JellyfinItem) {
        backgroundColor = .clear
        // Frosted-glass backing instead of a flat panel.
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        translatesAutoresizingMaskIntoConstraints = false

        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 10
        thumbnail.backgroundColor = AppTheme.Elevation.low
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbnail)

        upNextLabel.text = "UP NEXT"
        upNextLabel.font = AppTheme.font(15, weight: .bold)
        upNextLabel.textColor = AppTheme.textMuted
        upNextLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(upNextLabel)

        titleLabel.text = "S\(episode.parentIndexNumber ?? 0):E\(episode.indexNumber ?? 0) · \(episode.name)"
        titleLabel.font = AppTheme.font(24, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        subtitleLabel.text = episode.overview
        subtitleLabel.font = AppTheme.font(18)
        subtitleLabel.textColor = AppTheme.textMuted
        subtitleLabel.numberOfLines = 2
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(subtitleLabel)

        playButton.style(title: "Play Now", icon: "play.fill", isPrimary: true)
        playButton.addTarget(self, action: #selector(playTapped), for: .primaryActionTriggered)
        addSubview(playButton)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 640),

            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            thumbnail.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            thumbnail.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            thumbnail.widthAnchor.constraint(equalToConstant: 280),
            thumbnail.heightAnchor.constraint(equalToConstant: 158),

            upNextLabel.topAnchor.constraint(equalTo: thumbnail.topAnchor),
            upNextLabel.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 24),

            titleLabel.topAnchor.constraint(equalTo: upNextLabel.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: upNextLabel.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            subtitleLabel.leadingAnchor.constraint(equalTo: upNextLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            playButton.leadingAnchor.constraint(equalTo: upNextLabel.leadingAnchor),
            playButton.bottomAnchor.constraint(equalTo: thumbnail.bottomAnchor),

            // Glass fills the whole card, behind all content.
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func loadThumb(for episode: JellyfinItem) {
        let url = JellyfinAPI.shared.imageURL(itemId: episode.id, imageType: "Primary", maxWidth: 600)
        loadTask = Task { [weak self] in
            let image = await ImageLoader.shared.loadImage(from: url)
            guard let self, !Task.isCancelled else { return }
            self.thumbnail.image = image
        }
    }

    // MARK: - Countdown

    /// Starts the auto-play countdown. The ring drains over `seconds`.
    func startCountdown(seconds: Int = 12) {
        remaining = seconds
        layoutIfNeeded()
        setupRing()
        animateRing(duration: Double(seconds))

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            self.remaining -= 1
            if self.remaining <= 0 {
                t.invalidate()
                self.onPlay?()
            }
        }
    }

    func stopCountdown() {
        timer?.invalidate()
        timer = nil
        ringLayer.removeAllAnimations()
    }

    private func setupRing() {
        let size: CGFloat = 56
        let center = CGPoint(x: bounds.width - 24 - size / 2, y: bounds.height / 2)
        let path = UIBezierPath(arcCenter: center, radius: size / 2,
                                startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true)

        ringTrack.path = path.cgPath
        ringTrack.strokeColor = UIColor.white.withAlphaComponent(0.15).cgColor
        ringTrack.fillColor = UIColor.clear.cgColor
        ringTrack.lineWidth = 4
        if ringTrack.superlayer == nil { layer.addSublayer(ringTrack) }

        ringLayer.path = path.cgPath
        ringLayer.strokeColor = UIColor.white.cgColor
        ringLayer.fillColor = UIColor.clear.cgColor
        ringLayer.lineWidth = 4
        ringLayer.lineCap = .round
        ringLayer.strokeEnd = 1
        if ringLayer.superlayer == nil { layer.addSublayer(ringLayer) }
    }

    private func animateRing(duration: Double) {
        let anim = CABasicAnimation(keyPath: "strokeEnd")
        anim.fromValue = 1
        anim.toValue = 0
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false
        ringLayer.add(anim, forKey: "drain")
    }

    @objc private func playTapped() {
        stopCountdown()
        onPlay?()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [playButton] }
}
