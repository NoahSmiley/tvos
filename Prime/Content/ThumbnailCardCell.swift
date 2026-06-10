import UIKit

final class ThumbnailCardCell: UICollectionViewCell {

    private let thumbContainer = UIView()
    private let thumbImageView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let progressBar = UIView()
    private let progressFill = UIView()
    /// Centered play glyph revealed on focus — selection resumes playback
    /// immediately, and the glyph says so.
    private let playOverlay = UIImageView()
    private var progressWidthConstraint: NSLayoutConstraint?

    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        contentView.backgroundColor = .clear

        // Thumbnail container — only this gets the rounded corners and focus
        // shadow. Title sits underneath as plain text on the page background.
        thumbContainer.layer.cornerRadius = Layout.cornerRadius
        thumbContainer.layer.cornerCurve = .continuous
        thumbContainer.clipsToBounds = true
        thumbContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(thumbContainer)

        thumbImageView.contentMode = .scaleAspectFill
        thumbImageView.clipsToBounds = true
        thumbImageView.backgroundColor = UIColor(white: 0.12, alpha: 1)
        thumbImageView.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.addSubview(thumbImageView)

        titleLabel.font = AppTheme.font(22, weight: .semibold)
        titleLabel.textColor = UIColor(white: 0.85, alpha: 1)
        titleLabel.numberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(titleLabel)

        subtitleLabel.font = AppTheme.font(18)
        subtitleLabel.textColor = UIColor(white: 0.55, alpha: 1)
        subtitleLabel.numberOfLines = 1
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(subtitleLabel)

        progressBar.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.isHidden = true
        thumbContainer.addSubview(progressBar)

        progressFill.backgroundColor = AppTheme.textActive
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressBar.addSubview(progressFill)

        playOverlay.image = UIImage(
            systemName: "play.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 58, weight: .regular)
        )
        playOverlay.tintColor = UIColor(white: 1, alpha: 0.95)
        playOverlay.alpha = 0
        playOverlay.layer.shadowColor = UIColor.black.cgColor
        playOverlay.layer.shadowOpacity = 0.55
        playOverlay.layer.shadowRadius = 14
        playOverlay.layer.shadowOffset = .zero
        // The glyph is a disc — an explicit path keeps CA from re-deriving
        // the shadow from alpha on every frame of the focus bloom.
        playOverlay.layer.shadowPath = UIBezierPath(
            ovalIn: CGRect(x: 0, y: 0, width: 58, height: 58)).cgPath
        playOverlay.translatesAutoresizingMaskIntoConstraints = false
        thumbContainer.addSubview(playOverlay)

        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = pw

        NSLayoutConstraint.activate([
            thumbContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            thumbContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            thumbContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbContainer.heightAnchor.constraint(equalTo: contentView.widthAnchor, multiplier: 9.0 / 16.0),

            thumbImageView.topAnchor.constraint(equalTo: thumbContainer.topAnchor),
            thumbImageView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            thumbImageView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),
            thumbImageView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor),

            titleLabel.topAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            progressBar.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 3),

            progressFill.topAnchor.constraint(equalTo: progressBar.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressBar.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressBar.bottomAnchor),
            pw,

            playOverlay.centerXAnchor.constraint(equalTo: thumbContainer.centerXAnchor),
            playOverlay.centerYAnchor.constraint(equalTo: thumbContainer.centerYAnchor)
        ])
    }

    func configure(with item: JellyfinItem) {
        if item.type == "Episode", let seriesName = item.seriesName {
            // Episode: show series name prominently, episode info below
            titleLabel.text = seriesName
            var epText = ""
            if let s = item.parentIndexNumber, let e = item.indexNumber {
                epText = "S\(s):E\(e) "
            }
            epText += item.name
            subtitleLabel.text = epText
        } else {
            // Movie or other: show name
            titleLabel.text = item.name
            subtitleLabel.text = nil
        }

        // On a partially-watched item, surface "23 min left" — the premium
        // Continue Watching affordance.
        if let mins = item.minutesRemaining {
            let prefix = subtitleLabel.text.map { "\($0)  ·  " } ?? ""
            subtitleLabel.text = "\(prefix)\(mins) min left"
        }

        // Progress
        if let percentage = item.userData?.playedPercentage, percentage > 0 {
            progressBar.isHidden = false
            progressFraction = CGFloat(percentage / 100.0)
            setNeedsLayout()
        } else {
            progressBar.isHidden = true
            progressFraction = 0
        }

        // Load thumbnail — use backdrop for episodes (horizontal), fall back to primary
        loadTask?.cancel()
        thumbImageView.image = nil
        loadTask = Task { [weak self] in
            let start = CACurrentMediaTime()
            let url = item.backdropImageURL ?? item.primaryImageURL
            let image = await ImageLoader.shared.loadImage(from: url)
            guard let self, !Task.isCancelled else { return }
            self.thumbImageView.setImage(image, loadedIn: CACurrentMediaTime() - start)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        thumbImageView.image = nil
        progressBar.isHidden = true
        progressFraction = 0
        removeFocusParallax()
    }

    /// Progress fill driven from layout, never from a forced synchronous
    /// layout pass inside configure (a scroll-path hitch).
    private var progressFraction: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        progressWidthConstraint?.constant = thumbContainer.bounds.width * progressFraction
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                Shadow.lifted.apply(to: self.thumbContainer.layer)
                self.titleLabel.textColor = .white
            } else {
                self.thumbContainer.layer.shadowOpacity = 0
                self.titleLabel.textColor = UIColor(white: 0.85, alpha: 1)
            }
        }, completion: nil)

        // Scale pops on the focus spring; the play glyph blooms in slightly
        // behind it instead of switching on.
        if isFocused {
            playOverlay.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        }
        Motion.focusSpring {
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.07, y: 1.07)
                self.playOverlay.alpha = 1
                self.playOverlay.transform = .identity
            } else {
                self.transform = .identity
                self.playOverlay.alpha = 0
                self.playOverlay.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            }
        }

        if isFocused {
            addFocusParallax(translation: 8, rotation: 0.016, specularIn: thumbContainer)
        } else {
            removeFocusParallax()
        }
    }
}
