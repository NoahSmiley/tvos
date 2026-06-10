import UIKit
import AVFoundation

/// Frames captured from the billboard's live preview, by streamId. The guide
/// data carries no artwork, so the app generates its own: every channel you
/// preview contributes a real program still that the channel cards then wear
/// as backdrops.
enum ChannelStills {
    static let cache = NSCache<NSNumber, UIImage>()
    static func still(for streamId: Int) -> UIImage? {
        cache.object(forKey: NSNumber(value: streamId))
    }
}

extension Notification.Name {
    static let channelStillCaptured = Notification.Name("me.athion.prime.channelStillCaptured")
}

/// Cinematic "On Now" billboard for Live TV. Reflects the focused channel:
/// the editorial column (logo, program title, time range, synopsis) updates
/// instantly, and after focus settles a MUTED live preview of the actual
/// stream fades in behind the scrims — browsing reads as flipping through
/// a wall of live television rather than a grid of gray boxes.
///
/// The preview is debounced and single-instance, and `stopPreview()` is
/// called before real playback presents, so single-connection IPTV
/// providers only ever see one stream at a time.
final class LiveTVHeroView: UIView {

    private final class PreviewVideoView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    // Backdrop stack: channel-color wash at the back, live video above it,
    // scrims on top keeping the text column legible.
    private let baseGradient = CAGradientLayer()
    private let previewView = PreviewVideoView()
    private let leftScrim = CAGradientLayer()
    private let bottomGradient = CAGradientLayer()

    private let logoImageView = UIImageView()
    private let eyebrowLabel = UILabel()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let descLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidth: NSLayoutConstraint?
    private let watchButton = FocusableButton()

    /// Plays the billboard's channel. Also what makes the hero focusable —
    /// without a focusable element here, upward navigation dead-ended at the
    /// first shelf and the page could never scroll back to the top.
    var onWatch: ((Int) -> Void)?

    private(set) var currentStreamId: Int = -1
    private var currentProgram: XtreamEPGEntry?
    private var previewTask: Task<Void, Never>?
    private var player: AVPlayer?
    private var statusObserver: NSKeyValueObservation?
    private var logoTask: Task<Void, Never>?
    private var tickTimer: Timer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var captureTask: Task<Void, Never>?
    /// False while the billboard is scrolled out of view — no preview (and
    /// no held provider connection) for a billboard nobody can see.
    private var isOnscreen = true

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        backgroundColor = AppTheme.background

        baseGradient.colors = [UIColor(white: 0.10, alpha: 1).cgColor, AppTheme.background.cgColor]
        baseGradient.locations = [0.0, 1.0]
        layer.addSublayer(baseGradient)

        previewView.alpha = 0
        previewView.playerLayer.videoGravity = .resizeAspectFill
        previewView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(previewView)

        // Same scrim language as the Home hero: text always reads.
        leftScrim.colors = [
            UIColor(white: 0.01, alpha: 0.94).cgColor,
            UIColor(white: 0.01, alpha: 0.55).cgColor,
            UIColor.clear.cgColor
        ]
        leftScrim.locations = [0.0, 0.42, 0.75]
        leftScrim.startPoint = CGPoint(x: 0, y: 0.5)
        leftScrim.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(leftScrim)

        bottomGradient.colors = [
            UIColor.clear.cgColor,
            UIColor(white: 0.01, alpha: 0.5).cgColor,
            AppTheme.background.cgColor
        ]
        bottomGradient.locations = [0.0, 0.72, 1.0]
        layer.addSublayer(bottomGradient)

        logoImageView.contentMode = .scaleAspectFit
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(logoImageView)

        // "● ON NOW" — the page's one live signifier (the per-card badges
        // said LIVE eight hundred times; restraint is the premium read).
        let eyebrow = NSMutableAttributedString(string: "●  ", attributes: [
            .foregroundColor: AppTheme.liveRed,
            .font: AppTheme.font(16, weight: .bold)
        ])
        eyebrow.append(NSAttributedString(string: "ON NOW", attributes: [
            .foregroundColor: UIColor(white: 0.85, alpha: 1),
            .font: AppTheme.font(17, weight: .bold),
            .kern: 3.2
        ]))
        eyebrowLabel.attributedText = eyebrow
        eyebrowLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(eyebrowLabel)

        titleLabel.font = AppTheme.font(46, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(metaLabel)

        descLabel.font = AppTheme.font(21)
        descLabel.textColor = UIColor(white: 0.72, alpha: 1)
        descLabel.numberOfLines = 2
        descLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(descLabel)

        progressTrack.backgroundColor = UIColor(white: 1, alpha: 0.14)
        progressTrack.layer.cornerRadius = 1.5
        progressTrack.isHidden = true
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progressTrack)

        progressFill.backgroundColor = AppTheme.accent
        progressFill.layer.cornerRadius = 1.5
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)
        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidth = pw

        watchButton.style(title: "Watch", icon: "play.fill", isPrimary: true)
        watchButton.addTarget(self, action: #selector(watchTapped), for: .primaryActionTriggered)
        watchButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(watchButton)

        let lead = Layout.screenPadding

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 460),

            previewView.topAnchor.constraint(equalTo: topAnchor),
            previewView.leadingAnchor.constraint(equalTo: leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: trailingAnchor),
            previewView.bottomAnchor.constraint(equalTo: bottomAnchor),

            logoImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            logoImageView.bottomAnchor.constraint(equalTo: eyebrowLabel.topAnchor, constant: -22),
            logoImageView.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            logoImageView.heightAnchor.constraint(equalToConstant: 64),

            eyebrowLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            eyebrowLabel.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: -14),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 980),
            titleLabel.bottomAnchor.constraint(equalTo: metaLabel.topAnchor, constant: -12),

            metaLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            metaLabel.bottomAnchor.constraint(equalTo: descLabel.topAnchor, constant: -12),

            descLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            descLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 880),
            descLabel.bottomAnchor.constraint(equalTo: progressTrack.topAnchor, constant: -20),

            progressTrack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            progressTrack.widthAnchor.constraint(equalToConstant: 360),
            progressTrack.heightAnchor.constraint(equalToConstant: 3),
            progressTrack.bottomAnchor.constraint(equalTo: watchButton.topAnchor, constant: -26),

            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            pw,

            watchButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            watchButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -34)
        ])

        // Reachable from any horizontal position in the shelf below.
        addRowFocusGuide(over: watchButton, preferring: [watchButton])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func watchTapped() {
        guard currentStreamId != -1 else { return }
        onWatch?(currentStreamId)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseGradient.frame = bounds
        leftScrim.frame = bounds
        bottomGradient.frame = bounds
        CATransaction.commit()
    }

    // MARK: - Content

    func update(stream: XtreamStream, cleanName: String,
                program: XtreamEPGEntry?, fallbackIcon: URL?) {
        let changed = stream.streamId != currentStreamId
        currentStreamId = stream.streamId
        currentProgram = program
        currentCleanName = cleanName

        titleLabel.text = program?.decodedTitle ?? cleanName
        metaLabel.attributedText = Self.metaText(channel: cleanName, program: program)
        // Some providers send the title again as the description — that's
        // not a synopsis, drop it.
        let desc = program?.decodedDescription
        descLabel.text = (desc == program?.decodedTitle) ? nil : desc
        refreshProgress()

        guard changed else { return }
        loadLogo(stream: stream, fallbackIcon: fallbackIcon)
        // The old channel's frame must not linger under the new title.
        stopPlayerOnly()
        schedulePreview(streamId: stream.streamId)
    }

    /// EPG arriving for the channel currently on the billboard.
    func updateProgram(_ program: XtreamEPGEntry) {
        currentProgram = program
        titleLabel.text = program.decodedTitle
        metaLabel.attributedText = Self.metaText(channel: currentCleanName, program: program)
        let desc = program.decodedDescription
        descLabel.text = (desc == program.decodedTitle) ? nil : desc
        refreshProgress()
    }

    private var currentCleanName: String = ""

    private static func metaText(channel: String, program: XtreamEPGEntry?) -> NSAttributedString {
        // With no program data the title IS the channel name — repeating it
        // here read as a glitch. The meta line then just says LIVE.
        var parts: [String] = []
        if let program,
           let start = XtreamAPI.epgDateFormatter.date(from: program.start),
           let end = XtreamAPI.epgDateFormatter.date(from: program.end) {
            parts.append(channel.uppercased())
            let f = XtreamAPI.epgDisplayFormatter
            parts.append("\(f.string(from: start)) – \(f.string(from: end))".uppercased())
            if let mins = program.minutesRemaining { parts.append("\(mins)M LEFT") }
        } else {
            parts.append("LIVE")
        }

        let result = NSMutableAttributedString()
        for (i, part) in parts.enumerated() {
            if i > 0 {
                result.append(NSAttributedString(string: "  ·  ", attributes: [
                    .foregroundColor: UIColor(white: 1, alpha: 0.3),
                    .font: AppTheme.font(18, weight: .semibold)
                ]))
            }
            result.append(NSAttributedString(string: part, attributes: [
                .foregroundColor: UIColor(white: 0.82, alpha: 1),
                .font: AppTheme.font(18, weight: .semibold),
                .kern: 1.8
            ]))
        }
        return result
    }

    private func refreshProgress() {
        guard let program = currentProgram,
              let start = XtreamAPI.epgDateFormatter.date(from: program.start),
              let end = XtreamAPI.epgDateFormatter.date(from: program.end),
              end > start else {
            progressTrack.isHidden = true
            return
        }
        let fraction = min(max(Date().timeIntervalSince(start) / end.timeIntervalSince(start), 0), 1)
        progressWidth?.constant = 360 * fraction
        progressTrack.isHidden = false
    }

    private func loadLogo(stream: XtreamStream, fallbackIcon: URL?) {
        logoTask?.cancel()
        logoImageView.image = nil

        let iconStr = stream.streamIcon ?? ""
        let isGeneric = iconStr.lowercased().contains("/4k.png")
        let url: URL? = isGeneric ? fallbackIcon : URL(string: iconStr)
        guard let url else { return }

        logoTask = Task { [weak self] in
            let img = await ImageLoader.shared.loadImage(from: url)
            guard let self, !Task.isCancelled, let img else { return }
            let (isDark, dominant) = await ImageLoader.cachedLogoAnalysis(for: img, key: url.absoluteString)
            guard !Task.isCancelled else { return }
            if isDark {
                self.logoImageView.image = img.withRenderingMode(.alwaysTemplate)
                self.logoImageView.tintColor = .white
            } else {
                self.logoImageView.image = img
                self.logoImageView.tintColor = nil
            }
            if let dominant {
                self.baseGradient.colors = [dominant.withAlphaComponent(0.35).cgColor,
                                            AppTheme.background.cgColor]
            }
        }
    }

    // MARK: - Live preview

    /// Called from the page's scroll: a billboard that's scrolled away
    /// releases its stream; scrolling back re-arms it.
    func setOnscreen(_ onscreen: Bool) {
        guard onscreen != isOnscreen else { return }
        isOnscreen = onscreen
        if !onscreen {
            stopPreview()
        } else if currentStreamId != -1, player == nil {
            schedulePreview(streamId: currentStreamId)
        }
    }

    /// Focus settles for a beat before we touch the network — rapid channel
    /// browsing must not open and drop provider connections per click.
    private func schedulePreview(streamId: Int) {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard let self, !Task.isCancelled, self.currentStreamId == streamId,
                  self.window != nil, self.isOnscreen else { return }
            self.startPreview(streamId: streamId)
        }
    }

    private func startPreview(streamId: Int) {
        guard let url = XtreamAPI.shared.streamURL(for: streamId) else { return }
        stopPlayerOnly()
        Log.info(.liveTV, "Preview start stream=\(streamId)")

        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        videoOutput = output

        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            let errorText = observed.error?.localizedDescription
            Task { @MainActor in
                guard let self, self.currentStreamId == streamId, self.player === p else { return }
                switch status {
                case .readyToPlay:
                    p.play()
                    UIView.animate(withDuration: 0.7, delay: 0, options: [.allowUserInteraction]) {
                        self.previewView.alpha = 1
                    }
                    self.scheduleStillCapture(streamId: streamId, item: observed, output: output)
                case .failed:
                    Log.error(.liveTV, "Preview failed stream=\(streamId): \(errorText ?? "unknown")")
                default:
                    break
                }
            }
        }
        previewView.playerLayer.player = p
        player = p
    }

    // MARK: - Still capture

    private static let stillContext = CIContext()

    /// A couple of seconds into the preview, lift one frame and hand it to
    /// the channel cards — the page's imagery grows out of actual browsing.
    private func scheduleStillCapture(streamId: Int, item: AVPlayerItem, output: AVPlayerItemVideoOutput) {
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard let self, !Task.isCancelled, self.currentStreamId == streamId,
                  self.player?.currentItem === item else { return }
            let time = item.currentTime()
            guard output.hasNewPixelBuffer(forItemTime: time),
                  let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else {
                // Stream not rendering yet — one retry covers slow starts.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, self.currentStreamId == streamId,
                      let retry = output.copyPixelBuffer(forItemTime: item.currentTime(),
                                                         itemTimeForDisplay: nil) else { return }
                Self.storeStill(retry, streamId: streamId)
                return
            }
            Self.storeStill(buffer, streamId: streamId)
        }
    }

    private static func storeStill(_ buffer: CVPixelBuffer, streamId: Int) {
        Task.detached(priority: .utility) {
            let ci = CIImage(cvPixelBuffer: buffer)
            // ~640px wide is plenty for a 320pt card backdrop.
            let scale = 640.0 / max(ci.extent.width, 1)
            let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cg = stillContext.createCGImage(scaled, from: scaled.extent) else { return }
            let image = UIImage(cgImage: cg)
            await MainActor.run {
                ChannelStills.cache.setObject(image, forKey: NSNumber(value: streamId))
                NotificationCenter.default.post(name: .channelStillCaptured, object: nil,
                                                userInfo: ["streamId": streamId])
            }
        }
    }

    /// Page hidden, or real playback about to start: release the stream
    /// connection immediately.
    func stopPreview() {
        previewTask?.cancel()
        stopPlayerOnly()
    }

    private func stopPlayerOnly() {
        captureTask?.cancel()
        captureTask = nil
        videoOutput = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        previewView.playerLayer.player = nil
        player = nil
        previewView.alpha = 0
    }

    // MARK: - Lifecycle

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopPreview()
            tickTimer?.invalidate()
            tickTimer = nil
        } else if tickTimer == nil {
            // Keep "32m left" and the elapsed bar honest while the page sits.
            tickTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.refreshProgress()
                if let program = self.currentProgram, let mins = program.minutesRemaining, mins >= 0 {
                    // Meta line re-renders with the fresh remaining time.
                    self.updateProgram(program)
                }
            }
        }
    }

    deinit {
        tickTimer?.invalidate()
        previewTask?.cancel()
        statusObserver?.invalidate()
    }
}
