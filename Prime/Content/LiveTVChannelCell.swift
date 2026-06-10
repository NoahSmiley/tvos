import UIKit

/// Reusable channel card for the Live TV rows. Visually identical to the old
/// always-alive LiveTVCard, but as a dequeued cell only ~visible instances
/// exist — the page went from ~800 live views (each fetching its logo at
/// init) to a few dozen, with logos loading as cards scroll into view.
final class LiveTVChannelCell: UICollectionViewCell {

    static let reuseId = "LiveTVChannelCell"

    private(set) var streamId: Int = -1

    private let logoImageView = UIImageView()
    private let channelNameLabel = UILabel()
    private let programTitleLabel = UILabel()
    private let programInfoLabel = UILabel()
    private let liveBadge = UILabel()
    private var loadTask: Task<Void, Never>?

    /// Elapsed progress of the current program — hidden until EPG resolves.
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidthConstraint: NSLayoutConstraint?

    private let gradientLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)

        // Shadow lives on the cell layer (unclipped); rounded content clips
        // inside contentView.
        clipsToBounds = false
        contentView.clipsToBounds = true
        contentView.layer.cornerRadius = 14
        contentView.backgroundColor = UIColor(white: 0.1, alpha: 1)

        gradientLayer.colors = [UIColor(white: 0.15, alpha: 1).cgColor, UIColor(white: 0.06, alpha: 1).cgColor]
        gradientLayer.locations = [0.0, 1.0]
        gradientLayer.cornerRadius = 14
        contentView.layer.insertSublayer(gradientLayer, at: 0)

        logoImageView.contentMode = .scaleAspectFit
        logoImageView.clipsToBounds = true
        logoImageView.tintColor = UIColor(white: 0.25, alpha: 1)
        logoImageView.image = UIImage(systemName: "tv")
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(logoImageView)

        liveBadge.text = " LIVE "
        liveBadge.font = AppTheme.font(13, weight: .bold)
        liveBadge.textColor = .white
        liveBadge.backgroundColor = AppTheme.liveRed
        liveBadge.layer.cornerRadius = 4
        liveBadge.clipsToBounds = true
        liveBadge.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(liveBadge)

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

        channelNameLabel.font = AppTheme.font(15, weight: .medium)
        channelNameLabel.textColor = UIColor(white: 0.4, alpha: 1)
        channelNameLabel.numberOfLines = 1
        channelNameLabel.isHidden = true // hidden until EPG loads
        channelNameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(channelNameLabel)

        progressTrack.backgroundColor = UIColor(white: 1, alpha: 0.14)
        progressTrack.isHidden = true
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(progressTrack)

        progressFill.backgroundColor = UIColor(white: 1, alpha: 0.85)
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)
        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = pw

        NSLayoutConstraint.activate([
            progressTrack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            pw,

            logoImageView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            logoImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor, constant: -30),
            logoImageView.widthAnchor.constraint(equalToConstant: 160),
            logoImageView.heightAnchor.constraint(equalToConstant: 100),

            liveBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            liveBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),

            programTitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            programTitleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            programTitleLabel.bottomAnchor.constraint(equalTo: programInfoLabel.topAnchor, constant: -3),

            programInfoLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            programInfoLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            programInfoLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),

            channelNameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            channelNameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = contentView.bounds
    }

    // MARK: - Configure

    func configure(stream: XtreamStream, cleanName: String,
                   fallbackIconURL: URL?, program: XtreamEPGEntry?) {
        streamId = stream.streamId

        channelNameLabel.text = cleanName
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
        gradientLayer.colors = [UIColor(white: 0.15, alpha: 1).cgColor, UIColor(white: 0.06, alpha: 1).cgColor]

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
            self.gradientLayer.colors = [color.withAlphaComponent(0.4).cgColor,
                                         AppTheme.background.cgColor]
        }
    }

    /// EPG arriving after the cell is onscreen.
    func applyProgram(_ program: XtreamEPGEntry) {
        programTitleLabel.text = program.decodedTitle
        channelNameLabel.isHidden = false

        var infoParts: [String] = []
        if let startDate = XtreamAPI.epgDateFormatter.date(from: program.start) {
            infoParts.append(XtreamAPI.epgDisplayFormatter.string(from: startDate))
        }
        if let mins = program.minutesRemaining {
            infoParts.append("\(mins)m left")
        }
        programInfoLabel.text = infoParts.joined(separator: " | ")

        if let startDate = XtreamAPI.epgDateFormatter.date(from: program.start),
           let endDate = XtreamAPI.epgDateFormatter.date(from: program.end),
           endDate > startDate {
            let elapsed = Date().timeIntervalSince(startDate)
            let total = endDate.timeIntervalSince(startDate)
            let fraction = min(max(elapsed / total, 0), 1)
            progressWidthConstraint?.constant = 280 * fraction
            progressTrack.isHidden = false
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        streamId = -1
        progressTrack.isHidden = true
        channelNameLabel.isHidden = true
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                self.layer.shadowPath = UIBezierPath(roundedRect: self.bounds, cornerRadius: 14).cgPath
                self.layer.shadowColor = UIColor.white.cgColor
                self.layer.shadowOpacity = 0.2
                self.layer.shadowRadius = 16
                self.layer.shadowOffset = .zero
                self.contentView.backgroundColor = UIColor(white: 0.14, alpha: 1)
            } else {
                self.transform = .identity
                self.layer.shadowOpacity = 0
                self.contentView.backgroundColor = UIColor(white: 0.1, alpha: 1)
            }
        }, completion: nil)
    }
}
