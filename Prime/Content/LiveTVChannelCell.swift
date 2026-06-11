import UIKit

/// Reusable channel card for the Live TV rows. Visually identical to the old
/// always-alive LiveTVCard, but as a dequeued cell only ~visible instances
/// exist — the page went from ~800 live views (each fetching its logo at
/// init) to a few dozen, with logos loading as cards scroll into view.
final class LiveTVChannelCell: UICollectionViewCell {

    static let reuseId = "LiveTVChannelCell"

    private(set) var streamId: Int = -1

    private let backdropImageView = UIImageView()
    private let backdropDim = UIView()
    private let logoImageView = UIImageView()
    private let channelNameLabel = UILabel()
    private let programTitleLabel = UILabel()
    private let programInfoLabel = UILabel()
    private var loadTask: Task<Void, Never>?
    /// Channel brand color (from the logo) — bleeds into the app's ambient
    /// background while focused, same as poster cards.
    private var ambientColor: UIColor?

    /// Elapsed progress of the current program — hidden until EPG resolves.
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidthConstraint: NSLayoutConstraint?

    private let gradientLayer = CAGradientLayer()
    private let textScrim = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)

        // Shadow lives on the cell layer (unclipped); rounded content clips
        // inside contentView.
        clipsToBounds = false
        contentView.clipsToBounds = true
        contentView.layer.cornerRadius = 16
        contentView.layer.cornerCurve = .continuous
        contentView.backgroundColor = UIColor(white: 0.07, alpha: 1)
        // Hairline edge — the same glass detail as badges and panels.
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = AppTheme.hairline.cgColor

        gradientLayer.colors = [UIColor(white: 0.13, alpha: 1).cgColor, UIColor(white: 0.05, alpha: 1).cgColor]
        gradientLayer.locations = [0.0, 1.0]
        gradientLayer.cornerRadius = 16
        contentView.layer.insertSublayer(gradientLayer, at: 0)

        // Live still captured while this channel was previewed — real
        // program imagery under the brand layer.
        backdropImageView.contentMode = .scaleAspectFill
        backdropImageView.clipsToBounds = true
        backdropImageView.alpha = 0
        backdropImageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(backdropImageView)

        backdropDim.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        backdropDim.alpha = 0
        backdropDim.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(backdropDim)

        // Bottom scrim under the text zone — program titles read over any
        // brand color or captured still.
        textScrim.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.62).cgColor]
        textScrim.locations = [0.38, 1.0]
        contentView.layer.addSublayer(textScrim)

        logoImageView.contentMode = .scaleAspectFit
        logoImageView.clipsToBounds = true
        logoImageView.tintColor = UIColor(white: 0.25, alpha: 1)
        logoImageView.image = UIImage(systemName: "tv")
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(logoImageView)

        programTitleLabel.font = AppTheme.font(22, weight: .bold)
        programTitleLabel.textColor = .white
        programTitleLabel.numberOfLines = 1
        programTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(programTitleLabel)

        programInfoLabel.font = AppTheme.font(16, weight: .medium)
        programInfoLabel.textColor = UIColor(white: 0.5, alpha: 1)
        programInfoLabel.numberOfLines = 1
        programInfoLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(programInfoLabel)

        channelNameLabel.font = AppTheme.font(14, weight: .semibold)
        channelNameLabel.textColor = UIColor(white: 0.45, alpha: 1)
        channelNameLabel.numberOfLines = 1
        channelNameLabel.isHidden = true // hidden until EPG loads
        channelNameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(channelNameLabel)

        progressTrack.backgroundColor = UIColor(white: 1, alpha: 0.14)
        progressTrack.isHidden = true
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(progressTrack)

        progressFill.backgroundColor = AppTheme.accent
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)
        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = pw

        NSLayoutConstraint.activate([
            backdropImageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            backdropImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            backdropImageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            backdropImageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            backdropDim.topAnchor.constraint(equalTo: contentView.topAnchor),
            backdropDim.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            backdropDim.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            backdropDim.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            progressTrack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            pw,

            logoImageView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            logoImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor, constant: -26),
            logoImageView.widthAnchor.constraint(equalToConstant: 150),
            logoImageView.heightAnchor.constraint(equalToConstant: 80),

            programTitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            programTitleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            programTitleLabel.bottomAnchor.constraint(equalTo: programInfoLabel.topAnchor, constant: -2),

            programInfoLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            programInfoLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            programInfoLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),

            channelNameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            channelNameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = contentView.bounds
        textScrim.frame = contentView.bounds
        CATransaction.commit()
        progressWidthConstraint?.constant = contentView.bounds.width * progressFraction
    }

    // MARK: - Configure

    func configure(stream: XtreamStream, cleanName: String,
                   fallbackIconURL: URL?, program: LiveProgram?) {
        streamId = stream.streamId

        // The little clock marks catch-up: this channel can Start Over.
        let nameText = NSMutableAttributedString(
            string: cleanName.uppercased(), attributes: [.kern: 1.4])
        if stream.hasArchive {
            nameText.append(NSAttributedString(string: "  ⏱", attributes: [
                .font: AppTheme.font(12), .foregroundColor: UIColor(white: 0.45, alpha: 1)
            ]))
        }
        channelNameLabel.attributedText = nameText
        if let program {
            applyProgram(program)
        } else {
            programTitleLabel.text = cleanName    // until EPG resolves
            programInfoLabel.text = nil
            channelNameLabel.isHidden = true
            progressTrack.isHidden = true
        }

        loadTask?.cancel()
        logoImageView.image = UIImage(systemName: "tv")
        logoImageView.tintColor = UIColor(white: 0.25, alpha: 1)
        gradientLayer.colors = [UIColor(white: 0.13, alpha: 1).cgColor, UIColor(white: 0.05, alpha: 1).cgColor]
        applyFrames(ChannelStills.frames(for: stream.streamId), animated: false)

        let iconStr = stream.streamIcon ?? ""
        let isGenericIcon = iconStr.lowercased().contains("/4k.png")
        let url: URL?
        if isGenericIcon {
            url = fallbackIconURL
        } else if !iconStr.isEmpty {
            url = URL(string: iconStr)
        } else {
            url = nil
        }
        guard let url else { return }

        loadTask = Task { [weak self] in
            let img = await ImageLoader.shared.loadImage(from: url)
            guard let self, !Task.isCancelled, let img else { return }
            // Pixel analysis decodes the bitmap — off-main, memoized per URL.
            let (isDark, dominant) = await ImageLoader.cachedLogoAnalysis(
                for: img, key: url.absoluteString)
            guard !Task.isCancelled else { return }

            // Very dark logos render white via template mode
            if isDark {
                self.logoImageView.image = img.withRenderingMode(.alwaysTemplate)
                self.logoImageView.tintColor = .white
            } else {
                self.logoImageView.image = img
                self.logoImageView.tintColor = nil
            }

            // Dominant color drives the gradient background
            let color = dominant ?? UIColor(white: 0.15, alpha: 1)
            self.ambientColor = dominant
            self.gradientLayer.colors = [color.withAlphaComponent(0.45).cgColor,
                                         AppTheme.background.cgColor]
            if self.isFocused, let dominant {
                AmbientBackground.shared.apply(dominant)
            }
        }
    }

    /// Live frames captured from the billboard preview of this channel —
    /// one frame shows as a still, a burst loops like live television.
    func applyFrames(_ frames: [UIImage], animated: Bool) {
        backdropImageView.stopAnimating()
        backdropImageView.animationImages = nil
        if frames.count > 1 {
            backdropImageView.image = frames[0]
            backdropImageView.animationImages = frames
            backdropImageView.animationDuration = Double(frames.count) * 0.7
            backdropImageView.animationRepeatCount = 0
            backdropImageView.startAnimating()
        } else {
            backdropImageView.image = frames.first
        }
        let target: CGFloat = frames.isEmpty ? 0 : 1
        if animated {
            UIView.animate(withDuration: 0.5, delay: 0, options: [.allowUserInteraction]) {
                self.backdropImageView.alpha = target
                self.backdropDim.alpha = target
            }
        } else {
            backdropImageView.alpha = target
            backdropDim.alpha = target
        }
    }

    /// Guide data arriving after the cell is onscreen.
    func applyProgram(_ program: LiveProgram) {
        programTitleLabel.text = program.title
        channelNameLabel.isHidden = false

        var infoParts: [String] = [XtreamAPI.epgDisplayFormatter.string(from: program.start)]
        if let mins = program.minutesRemaining {
            infoParts.append("\(mins)m left")
        }
        programInfoLabel.text = infoParts.joined(separator: " | ")

        progressFraction = CGFloat(program.progress)
        progressWidthConstraint?.constant = contentView.bounds.width * progressFraction
        progressTrack.isHidden = false
    }

    private var progressFraction: CGFloat = 0

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        streamId = -1
        ambientColor = nil
        progressFraction = 0
        progressTrack.isHidden = true
        channelNameLabel.isHidden = true
        backdropImageView.stopAnimating()
        backdropImageView.animationImages = nil
        backdropImageView.image = nil
        backdropImageView.alpha = 0
        backdropDim.alpha = 0
        removeFocusParallax()
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                Shadow.lifted.apply(to: self.layer)
                self.contentView.backgroundColor = UIColor(white: 0.12, alpha: 1)
            } else {
                self.layer.shadowOpacity = 0
                self.contentView.backgroundColor = UIColor(white: 0.07, alpha: 1)
            }
        }, completion: nil)

        Motion.focusSpring {
            self.transform = self.isFocused
                ? CGAffineTransform(scaleX: 1.08, y: 1.08)
                : .identity
        }

        if isFocused {
            addFocusParallax(translation: 6, rotation: 0.014, specularIn: contentView)
            if let ambientColor {
                AmbientBackground.shared.apply(ambientColor)
            }
        } else {
            removeFocusParallax()
        }
    }
}
