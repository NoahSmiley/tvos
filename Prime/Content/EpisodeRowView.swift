import UIKit

final class EpisodeRowView: UIView {

    var onSelect: ((JellyfinItem) -> Void)?

    private let episode: JellyfinItem
    private let thumbImageView = UIImageView()
    private let badgeLabel = UILabel()
    private let badgeContainer = UIView()
    private let epTitleLabel = UILabel()
    private let durationLabel = UILabel()
    private let overviewLabel = UILabel()
    private let progressBar = UIView()
    private let progressFill = UIView()
    private var progressWidthConstraint: NSLayoutConstraint?
    private let bgView = UIView()

    /// Filled circle + checkmark overlay in the top-right of the thumbnail
    /// to indicate the episode is fully watched.
    private let watchedBadge = UIImageView()

    /// Centered play glyph revealed on focus — episodes play on select.
    private let playOverlay = UIImageView()

    private var loadTask: Task<Void, Never>?

    private let thumbWidth: CGFloat = 320
    private let thumbHeight: CGFloat = 180

    init(episode: JellyfinItem) {
        self.episode = episode
        super.init(frame: .zero)
        setupViews()
        configure()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { true }

    private func setupViews() {
        bgView.backgroundColor = .clear
        bgView.layer.cornerRadius = 14
        bgView.layer.cornerCurve = .continuous
        bgView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bgView)

        // Thumbnail
        thumbImageView.contentMode = .scaleAspectFill
        thumbImageView.clipsToBounds = true
        // The source still's natural size must have ZERO say in layout —
        // image views resist compression at 750 by default, which let big
        // source images out-vote the 320x180 spec per-row.
        thumbImageView.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        thumbImageView.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
        thumbImageView.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        thumbImageView.setContentCompressionResistancePriority(UILayoutPriority(1), for: .vertical)
        thumbImageView.layer.cornerRadius = 10
        thumbImageView.layer.cornerCurve = .continuous
        thumbImageView.backgroundColor = UIColor(white: 0.12, alpha: 1)
        thumbImageView.translatesAutoresizingMaskIntoConstraints = false
        bgView.addSubview(thumbImageView)

        // Progress bar on thumbnail
        progressBar.backgroundColor = UIColor(white: 0.3, alpha: 1)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.isHidden = true
        thumbImageView.addSubview(progressBar)

        progressFill.backgroundColor = AppTheme.accent
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressBar.addSubview(progressFill)

        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = pw

        // Watched checkmark badge overlay on the thumbnail
        watchedBadge.image = UIImage(
            systemName: "checkmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
        )
        watchedBadge.tintColor = .white
        watchedBadge.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        watchedBadge.layer.cornerRadius = 16
        watchedBadge.clipsToBounds = true
        watchedBadge.contentMode = .center
        watchedBadge.isHidden = true
        watchedBadge.translatesAutoresizingMaskIntoConstraints = false
        thumbImageView.addSubview(watchedBadge)

        playOverlay.image = UIImage(
            systemName: "play.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 46, weight: .regular)
        )
        playOverlay.tintColor = UIColor(white: 1, alpha: 0.95)
        playOverlay.alpha = 0
        playOverlay.layer.shadowColor = UIColor.black.cgColor
        playOverlay.layer.shadowOpacity = 0.55
        playOverlay.layer.shadowRadius = 12
        playOverlay.layer.shadowOffset = .zero
        // The glyph is a disc — an explicit path keeps CA from re-deriving
        // the shadow from alpha on every frame of the focus bloom.
        playOverlay.layer.shadowPath = UIBezierPath(
            ovalIn: CGRect(x: 0, y: 0, width: 46, height: 46)).cgPath
        playOverlay.translatesAutoresizingMaskIntoConstraints = false
        thumbImageView.addSubview(playOverlay)

        // Episode badge — quiet glass chip ("E1"), not a loud white block
        badgeContainer.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        badgeContainer.layer.cornerRadius = 6
        badgeContainer.layer.borderWidth = 1
        badgeContainer.layer.borderColor = AppTheme.hairline.cgColor
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
        badgeContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

        badgeLabel.font = AppTheme.font(19, weight: .semibold)
        badgeLabel.textColor = UIColor(white: 0.92, alpha: 1)
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeContainer.addSubview(badgeLabel)

        // Title
        epTitleLabel.font = AppTheme.font(26, weight: .semibold)
        epTitleLabel.textColor = .white
        epTitleLabel.numberOfLines = 1
        epTitleLabel.lineBreakMode = .byTruncatingTail
        epTitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        epTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Duration
        durationLabel.font = AppTheme.font(20)
        durationLabel.textColor = UIColor(white: 0.5, alpha: 1)
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        // Title row: badge + title + duration
        let titleRow = UIStackView(arrangedSubviews: [badgeContainer, epTitleLabel, durationLabel])
        titleRow.axis = .horizontal
        titleRow.spacing = 12
        titleRow.alignment = .center
        titleRow.distribution = .fill
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        // Overview
        overviewLabel.font = AppTheme.font(20)
        overviewLabel.textColor = UIColor(white: 0.5, alpha: 1)
        overviewLabel.numberOfLines = 2
        overviewLabel.translatesAutoresizingMaskIntoConstraints = false

        // Text stack
        let textStack = UIStackView(arrangedSubviews: [titleRow, overviewLabel])
        textStack.axis = .vertical
        textStack.spacing = 8
        textStack.translatesAutoresizingMaskIntoConstraints = false
        bgView.addSubview(textStack)

        // 999 (not defaultHigh): the thumb's 320x180 must WIN against text
        // content sizing — at defaultHigh, rows with long overviews squeezed
        // their thumbs, so every episode still rendered a different size.
        // (999 instead of required still tolerates UIKit's transient 0-size
        // layout pass without console warnings.)
        let thumbW = thumbImageView.widthAnchor.constraint(equalToConstant: thumbWidth)
        thumbW.priority = UILayoutPriority(999)
        let thumbH = thumbImageView.heightAnchor.constraint(equalToConstant: thumbHeight)
        thumbH.priority = UILayoutPriority(999)
        let thumbBottom = thumbImageView.bottomAnchor.constraint(lessThanOrEqualTo: bgView.bottomAnchor, constant: -16)
        thumbBottom.priority = UILayoutPriority(999)
        // Row floor: thumb + insets, regardless of how short the text is.
        let rowFloor = bgView.heightAnchor.constraint(greaterThanOrEqualToConstant: thumbHeight + 32)
        rowFloor.priority = UILayoutPriority(999)
        rowFloor.isActive = true

        NSLayoutConstraint.activate([
            bgView.topAnchor.constraint(equalTo: topAnchor),
            bgView.leadingAnchor.constraint(equalTo: leadingAnchor),
            bgView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bgView.bottomAnchor.constraint(equalTo: bottomAnchor),

            thumbImageView.leadingAnchor.constraint(equalTo: bgView.leadingAnchor, constant: 16),
            thumbImageView.topAnchor.constraint(equalTo: bgView.topAnchor, constant: 16),
            thumbBottom,
            thumbW,
            thumbH,

            progressBar.bottomAnchor.constraint(equalTo: thumbImageView.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: thumbImageView.leadingAnchor, constant: 6),
            progressBar.trailingAnchor.constraint(equalTo: thumbImageView.trailingAnchor, constant: -6),
            progressBar.heightAnchor.constraint(equalToConstant: 4),
            progressFill.topAnchor.constraint(equalTo: progressBar.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressBar.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressBar.bottomAnchor),
            pw,

            watchedBadge.topAnchor.constraint(equalTo: thumbImageView.topAnchor, constant: 8),
            watchedBadge.trailingAnchor.constraint(equalTo: thumbImageView.trailingAnchor, constant: -8),
            watchedBadge.widthAnchor.constraint(equalToConstant: 32),
            watchedBadge.heightAnchor.constraint(equalToConstant: 32),

            playOverlay.centerXAnchor.constraint(equalTo: thumbImageView.centerXAnchor),
            playOverlay.centerYAnchor.constraint(equalTo: thumbImageView.centerYAnchor),

            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 4),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -4),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 10),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -10),

            textStack.leadingAnchor.constraint(equalTo: thumbImageView.trailingAnchor, constant: 24),
            textStack.trailingAnchor.constraint(equalTo: bgView.trailingAnchor, constant: -16),
            textStack.centerYAnchor.constraint(equalTo: bgView.centerYAnchor)
        ])
    }

    private func configure() {
        if let num = episode.indexNumber {
            badgeLabel.text = "E\(num)"
        }
        epTitleLabel.text = episode.name

        if let ticks = episode.runTimeTicks {
            let totalMinutes = Int(ticks / 600_000_000)
            let hours = totalMinutes / 60
            let mins = totalMinutes % 60
            durationLabel.text = hours > 0 ? "\(hours)h \(mins)m" : "\(mins)m"
        }

        overviewLabel.text = episode.overview

        // Watched / in-progress visual state.
        let isWatched = episode.userData?.played == true
        watchedBadge.isHidden = !isWatched

        // Dim watched episodes so the row reads as "behind you" at a glance.
        // Watched rows stay READABLE — the checkmark carries the state, a
        // gentle settle carries the mood. (0.45 across the board read as
        // blacked-out rows.)
        let dim: CGFloat = isWatched ? 0.85 : 1.0
        thumbImageView.alpha = dim
        epTitleLabel.alpha = isWatched ? 0.66 : 1.0
        overviewLabel.alpha = isWatched ? 0.55 : 1.0
        durationLabel.alpha = isWatched ? 0.55 : 1.0
        badgeContainer.alpha = isWatched ? 0.66 : 1.0

        // Progress bar only shows for partially-watched (and never on watched).
        // Width derives from the fixed thumb size — no forced layout needed.
        if !isWatched,
           let percentage = episode.userData?.playedPercentage,
           percentage > 0, percentage < 100 {
            progressBar.isHidden = false
            progressWidthConstraint?.constant = (thumbWidth - 12) * CGFloat(percentage / 100.0)
        } else {
            progressBar.isHidden = true
        }

        loadTask = Task { [weak self] in
            let start = CACurrentMediaTime()
            let url = episode.primaryImageURL ?? episode.backdropImageURL
            let image = await ImageLoader.shared.loadImage(from: url)
            if let self, !Task.isCancelled {
                // Watched rows rest dimmed — fade to that level, not to 1.
                self.thumbImageView.setImage(image, loadedIn: CACurrentMediaTime() - start,
                                             targetAlpha: dim)
            }
        }
    }

    /// Rows are torn down wholesale on season switches; without this their
    /// in-flight downloads kept the dead rows alive until completion.
    func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.bgView.backgroundColor = AppTheme.Elevation.low
                Shadow.soft.apply(to: self.bgView.layer)
            } else {
                self.bgView.backgroundColor = .clear
                self.bgView.layer.shadowOpacity = 0
            }
        }, completion: nil)

        if isFocused {
            playOverlay.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        }
        Motion.focusSpring {
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.015, y: 1.015)
                self.playOverlay.alpha = 1
                self.playOverlay.transform = .identity
            } else {
                self.transform = .identity
                self.playOverlay.alpha = 0
                self.playOverlay.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            }
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            if press.type == .select {
                onSelect?(episode)
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }
}

// MARK: - Focusable Button (no tvOS system glow)

