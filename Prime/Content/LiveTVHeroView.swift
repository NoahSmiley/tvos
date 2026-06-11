import UIKit
import AVFoundation

/// Frame bursts captured from the billboard's live preview, by streamId.
/// True per-card live streams are impossible on IPTV (every stream consumes
/// a provider connection), so each previewed channel contributes a short
/// flipbook — cards loop it and the page reads as live, YouTube TV-style,
/// at zero connection cost.
enum ChannelStills {
    final class FrameBox {
        var frames: [UIImage] = []
    }

    static let cache: NSCache<NSNumber, FrameBox> = {
        let c = NSCache<NSNumber, FrameBox>()
        c.countLimit = 24
        return c
    }()

    static func frames(for streamId: Int) -> [UIImage] {
        cache.object(forKey: NSNumber(value: streamId))?.frames ?? []
    }

    static func still(for streamId: Int) -> UIImage? {
        frames(for: streamId).first
    }

    /// Appends a frame, returning the new count. A fresh burst resets the box.
    static func append(_ image: UIImage, for streamId: Int, resetting: Bool) -> Int {
        let key = NSNumber(value: streamId)
        let box: FrameBox
        if !resetting, let existing = cache.object(forKey: key) {
            box = existing
        } else {
            box = FrameBox()
            cache.setObject(box, forKey: key)
        }
        box.frames.append(image)
        return box.frames.count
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
    private let startOverButton = FocusableButton()
    private let buttonRow = UIStackView()
    private let nextLabel = UILabel()

    /// Plays the billboard's channel. Also what makes the hero focusable —
    /// without a focusable element here, upward navigation dead-ended at the
    /// first shelf and the page could never scroll back to the top.
    var onWatch: ((Int) -> Void)?
    /// Catch-up: restart the current program from its beginning (archive
    /// channels only) — the Sky "watch from start" move.
    var onStartOver: ((Int, LiveProgram) -> Void)?

    private(set) var currentStreamId: Int = -1
    private var currentProgram: LiveProgram?
    private var currentNext: LiveProgram?
    private var currentHasArchive = false
    /// The channel whose video is currently on the billboard. Browsing must
    /// NOT kill this — it keeps playing until a NEW channel's stream is
    /// actually ready, then swaps seamlessly.
    private var previewingStreamId = -1
    private var pendingPlayer: AVPlayer?
    private var pendingObserver: NSKeyValueObservation?
    private var previewTask: Task<Void, Never>?
    private var player: AVPlayer?
    private var statusObserver: NSKeyValueObservation?
    private var logoTask: Task<Void, Never>?
    private var tickTimer: Timer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var captureTask: Task<Void, Never>?
    /// Idle harvesting: the account allows ONE stream, so while the user
    /// dwells, that stream moonlights — freezing the billboard on its last
    /// frame and tuning through visible cards to capture flipbook bursts.
    private var harvestTask: Task<Void, Never>?
    var harvestCandidates: (() -> [Int])?
    private let freezeFrame = UIImageView()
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

        // Covers the video with its own last frame while the connection is
        // off harvesting other channels.
        freezeFrame.contentMode = .scaleAspectFill
        freezeFrame.clipsToBounds = true
        freezeFrame.alpha = 0
        freezeFrame.translatesAutoresizingMaskIntoConstraints = false
        addSubview(freezeFrame)

        // Same scrim language as the Home hero: text always reads.
        // Strong only where the text actually sits; the right two-thirds of
        // the frame belongs to the video. (The previous 0.94/0.55-to-75%
        // grade read as a heavy vignette over the whole preview.)
        leftScrim.colors = [
            UIColor(white: 0.01, alpha: 0.86).cgColor,
            UIColor(white: 0.01, alpha: 0.38).cgColor,
            UIColor.clear.cgColor
        ]
        leftScrim.locations = [0.0, 0.34, 0.6]
        leftScrim.startPoint = CGPoint(x: 0, y: 0.5)
        leftScrim.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(leftScrim)

        bottomGradient.colors = [
            UIColor.clear.cgColor,
            UIColor(white: 0.01, alpha: 0.36).cgColor,
            AppTheme.background.cgColor
        ]
        bottomGradient.locations = [0.0, 0.78, 1.0]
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

        startOverButton.style(title: "Start Over", icon: "gobackward", isPrimary: false)
        startOverButton.addTarget(self, action: #selector(startOverTapped), for: .primaryActionTriggered)
        startOverButton.isHidden = true

        buttonRow.axis = .horizontal
        buttonRow.spacing = 16
        buttonRow.addArrangedSubview(watchButton)
        buttonRow.addArrangedSubview(startOverButton)
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttonRow)

        // "Next: The First 48 · 9:00pm" — the other half of broadcast TV.
        nextLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(nextLabel)

        let lead = Layout.screenPadding

        NSLayoutConstraint.activate([
            // Tall enough that a 16:9 stream keeps most of its frame —
            // at 460pt over half of every shot was cropped away.
            heightAnchor.constraint(equalToConstant: 620),

            previewView.topAnchor.constraint(equalTo: topAnchor),
            previewView.leadingAnchor.constraint(equalTo: leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: trailingAnchor),
            previewView.bottomAnchor.constraint(equalTo: bottomAnchor),

            freezeFrame.topAnchor.constraint(equalTo: topAnchor),
            freezeFrame.leadingAnchor.constraint(equalTo: leadingAnchor),
            freezeFrame.trailingAnchor.constraint(equalTo: trailingAnchor),
            freezeFrame.bottomAnchor.constraint(equalTo: bottomAnchor),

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
            progressTrack.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -26),

            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            pw,

            buttonRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: lead),
            buttonRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -34),

            nextLabel.leadingAnchor.constraint(equalTo: buttonRow.trailingAnchor, constant: 28),
            nextLabel.centerYAnchor.constraint(equalTo: buttonRow.centerYAnchor),
            nextLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Layout.trailingPadding)
        ])

        // Reachable from any horizontal position in the shelf below.
        addRowFocusGuide(over: buttonRow, preferring: [watchButton])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func watchTapped() {
        guard currentStreamId != -1 else { return }
        onWatch?(currentStreamId)
    }

    @objc private func startOverTapped() {
        guard currentStreamId != -1, let program = currentProgram else { return }
        onStartOver?(currentStreamId, program)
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
                now: LiveProgram?, next: LiveProgram?, fallbackIcon: URL?) {
        let changed = stream.streamId != currentStreamId
        currentStreamId = stream.streamId
        currentHasArchive = stream.hasArchive
        currentCleanName = cleanName
        applyPrograms(now: now, next: next)

        guard changed else { return }
        loadLogo(stream: stream, fallbackIcon: fallbackIcon)
        // Keep the current preview playing while the user browses — the
        // switch happens only after focus settles, and only once the new
        // stream is ready (no black gap, no churn).
        schedulePreview(streamId: stream.streamId)
    }

    /// Guide data arriving for the channel currently on the billboard.
    func updatePrograms(now: LiveProgram?, next: LiveProgram?) {
        applyPrograms(now: now, next: next)
    }

    private func applyPrograms(now: LiveProgram?, next: LiveProgram?) {
        currentProgram = now
        currentNext = next

        titleLabel.text = now?.title ?? currentCleanName
        metaLabel.attributedText = Self.metaText(channel: currentCleanName, program: now)
        // Some providers send the title again as the description — that's
        // not a synopsis, drop it.
        let desc = now?.desc
        descLabel.text = (desc == now?.title) ? nil : desc
        nextLabel.attributedText = Self.nextText(next)
        // Start Over needs both the archive right and a known start time.
        startOverButton.isHidden = !(currentHasArchive && now != nil)
        refreshProgress()
    }

    private var currentCleanName: String = ""

    private static func metaText(channel: String, program: LiveProgram?) -> NSAttributedString {
        // With no program data the title IS the channel name — repeating it
        // here read as a glitch. The meta line then just says LIVE.
        var parts: [String] = []
        if let program {
            parts.append(channel.uppercased())
            let f = XtreamAPI.epgDisplayFormatter
            parts.append("\(f.string(from: program.start)) – \(f.string(from: program.end))".uppercased())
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

    private static func nextText(_ next: LiveProgram?) -> NSAttributedString? {
        guard let next else { return nil }
        let result = NSMutableAttributedString(string: "NEXT  ", attributes: [
            .foregroundColor: UIColor(white: 1, alpha: 0.4),
            .font: AppTheme.font(16, weight: .bold),
            .kern: 2.0
        ])
        result.append(NSAttributedString(
            string: "\(next.title) · \(XtreamAPI.epgDisplayFormatter.string(from: next.start))",
            attributes: [
                .foregroundColor: UIColor(white: 0.65, alpha: 1),
                .font: AppTheme.font(19, weight: .medium)
            ]))
        return result
    }

    private func refreshProgress() {
        guard let program = currentProgram else {
            progressTrack.isHidden = true
            return
        }
        progressWidth?.constant = 360 * program.progress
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
        // Already showing this channel: nothing to do (returning focus to
        // the previewing channel keeps its video untouched).
        guard streamId != previewingStreamId else { return }
        previewTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard let self, !Task.isCancelled, self.currentStreamId == streamId,
                  self.previewingStreamId != streamId,
                  self.window != nil, self.isOnscreen else { return }
            self.startPreview(streamId: streamId)
        }
    }

    private func startPreview(streamId: Int) {
        guard let url = XtreamAPI.shared.streamURL(for: streamId) else { return }
        Log.info(.liveTV, "Preview start stream=\(streamId)")

        // Double-buffered: the candidate loads OFF-billboard while the old
        // preview keeps playing; the swap happens at readyToPlay.
        pendingObserver?.invalidate()
        pendingPlayer?.pause()

        let item = AVPlayerItem(url: url)
        // Spin-up knobs: start the moment the first segment is decodable.
        item.preferredForwardBufferDuration = 2
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)

        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        p.automaticallyWaitsToMinimizeStalling = false
        pendingPlayer = p

        pendingObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            let errorText = observed.error?.localizedDescription
            Task { @MainActor in
                guard let self, self.pendingPlayer === p else { return }
                switch status {
                case .readyToPlay:
                    guard self.currentStreamId == streamId else {
                        // Focus moved on while this loaded — discard quietly.
                        p.pause()
                        self.pendingPlayer = nil
                        self.pendingObserver?.invalidate()
                        return
                    }
                    // Seamless swap: old keeps its last frame until the new
                    // player takes the layer.
                    self.statusObserver?.invalidate()
                    self.player?.pause()
                    self.previewView.playerLayer.player = p
                    self.player = p
                    self.videoOutput = output
                    self.pendingPlayer = nil
                    self.previewingStreamId = streamId
                    p.play()
                    UIView.animate(withDuration: 0.4) { self.freezeFrame.alpha = 0 }
                    if self.previewView.alpha < 1 {
                        UIView.animate(withDuration: 0.7, delay: 0, options: [.allowUserInteraction]) {
                            self.previewView.alpha = 1
                        }
                    }
                    self.scheduleStillCapture(streamId: streamId, item: observed, output: output)
                    self.scheduleHarvest()
                case .failed:
                    Log.error(.liveTV, "Preview failed stream=\(streamId): \(errorText ?? "unknown")")
                    self.pendingPlayer = nil
                    self.pendingObserver?.invalidate()
                default:
                    break
                }
            }
        }
    }

    // MARK: - Still capture

    private static let stillContext = CIContext()

    /// A beat into the preview, lift a BURST of frames (~5s of television at
    /// ~1.5fps) and hand it to the channel cards as a loopable flipbook.
    private func scheduleStillCapture(streamId: Int, item: AVPlayerItem, output: AVPlayerItemVideoOutput) {
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            var captured = 0
            for _ in 0..<12 {
                guard let self, !Task.isCancelled, self.currentStreamId == streamId,
                      self.player?.currentItem === item else { return }
                let time = item.currentTime()
                if output.hasNewPixelBuffer(forItemTime: time),
                   let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                    captured += 1
                    Self.storeFrame(buffer, streamId: streamId, isFirst: captured == 1,
                                    burstDone: captured == 8)
                    if captured >= 8 { return }
                }
                try? await Task.sleep(nanoseconds: 650_000_000)
            }
        }
    }

    private static func storeFrame(_ buffer: CVPixelBuffer, streamId: Int,
                                   isFirst: Bool, burstDone: Bool) {
        Task.detached(priority: .utility) {
            let ci = CIImage(cvPixelBuffer: buffer)
            // ~480px wide is plenty for a 320pt card backdrop; JPEG-backed so
            // off-screen channels stay cheap until their frames render.
            let scale = 480.0 / max(ci.extent.width, 1)
            let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cg = stillContext.createCGImage(scaled, from: scaled.extent),
                  let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.7),
                  let image = UIImage(data: jpeg) else { return }
            await MainActor.run {
                let count = ChannelStills.append(image, for: streamId, resetting: isFirst)
                // Notify when the first frame lands (instant still) and when
                // the loop is worth animating.
                if count == 1 || count == 4 || burstDone {
                    NotificationCenter.default.post(name: .channelStillCaptured, object: nil,
                                                    userInfo: ["streamId": streamId])
                }
            }
        }
    }

    /// Page hidden, or real playback about to start: release the stream
    /// connection immediately.
    func stopPreview() {
        previewTask?.cancel()
        harvestTask?.cancel()
        stopPlayerOnly()
    }

    // MARK: - Idle harvesting (single-connection "wall of live")

    /// After the focused channel's burst lands and the user keeps dwelling,
    /// borrow the connection: freeze the billboard on its last frame, tune
    /// through visible cards lacking flipbooks, capture a burst each, then
    /// hand the glass back. Any focus change aborts instantly.
    private func scheduleHarvest() {
        harvestTask?.cancel()
        let anchor = currentStreamId
        harvestTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 11_000_000_000)
            guard let self, !Task.isCancelled, self.currentStreamId == anchor,
                  self.isOnscreen, self.window != nil else { return }
            await self.runHarvest(returningTo: anchor)
        }
    }

    private func runHarvest(returningTo anchor: Int) async {
        guard let targets = harvestCandidates?(),
              case let queue = targets.filter({ $0 != anchor }).prefix(6),
              !queue.isEmpty else { return }

        // Freeze the billboard on this channel's freshest frame.
        if let frame = ChannelStills.still(for: anchor) {
            freezeFrame.image = frame
            freezeFrame.alpha = 1
        }
        statusObserver?.invalidate()
        player?.pause()
        previewView.playerLayer.player = nil
        player = nil
        previewingStreamId = -1

        for streamId in queue {
            guard !Task.isCancelled, currentStreamId == anchor, isOnscreen, window != nil else { break }
            Log.info(.liveTV, "Harvest stream=\(streamId)")
            await harvestBurst(streamId: streamId)
        }

        // Hand the glass back to the focused channel.
        guard !Task.isCancelled, currentStreamId == anchor, isOnscreen, window != nil else { return }
        startPreview(streamId: anchor)
    }

    /// Tunes one channel headlessly (no layer) and captures a short burst.
    private func harvestBurst(streamId: Int) async {
        guard let url = XtreamAPI.shared.streamURL(for: streamId) else { return }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 2
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        p.automaticallyWaitsToMinimizeStalling = false
        defer { p.pause() }

        // Wait for ready (bounded), then play and lift frames.
        for _ in 0..<14 {
            if item.status == .readyToPlay { break }
            if item.status == .failed || Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard item.status == .readyToPlay else { return }
        p.play()
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        var captured = 0
        for _ in 0..<12 {
            guard !Task.isCancelled else { return }
            let time = item.currentTime()
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                captured += 1
                Self.storeFrame(buffer, streamId: streamId, isFirst: captured == 1,
                                burstDone: captured == 8)
                if captured >= 8 { return }
            }
            try? await Task.sleep(nanoseconds: 650_000_000)
        }
    }

    private func stopPlayerOnly() {
        captureTask?.cancel()
        captureTask = nil
        videoOutput = nil
        statusObserver?.invalidate()
        statusObserver = nil
        pendingObserver?.invalidate()
        pendingObserver = nil
        pendingPlayer?.pause()
        pendingPlayer = nil
        player?.pause()
        previewView.playerLayer.player = nil
        player = nil
        previewView.alpha = 0
        previewingStreamId = -1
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
                // Re-render remaining time and the elapsed bar.
                self.applyPrograms(now: self.currentProgram, next: self.currentNext)
            }
        }
    }

    deinit {
        tickTimer?.invalidate()
        previewTask?.cancel()
        statusObserver?.invalidate()
    }
}
