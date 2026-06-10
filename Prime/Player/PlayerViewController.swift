import UIKit
import AVKit

final class PlayerViewController: AVPlayerViewController {

    private var streamURL: URL
    private let itemId: String?
    private let mediaTitle: String
    private let startPositionTicks: Int64

    // Chapter-based features
    private var chapters: [JellyfinChapter] = []
    private var introStartSeconds: Double?
    private var introEndSeconds: Double?
    private var creditsStartSeconds: Double?
    private var totalDurationSeconds: Double?

    // Next episode
    private var nextEpisode: JellyfinItem?
    var onPlayNextEpisode: ((JellyfinItem) -> Void)?

    // Overlay buttons
    private let skipIntroButton = UIButton(type: .custom)
    private var skipIntroShown = false
    private var nextEpisodeShown = false

    /// Premium "Up Next" auto-play card (shown during credits in place of the
    /// plain next-episode button). Created lazily when credits begin.
    private var upNextCard: UpNextCardView?

    private var reportTimer: Timer?
    private var positionTimer: Timer?
    private var statusObserver: NSKeyValueObservation?

    /// Stable per-playback session ID. Jellyfin uses this to correlate
    /// Start/Progress/Stopped reports and persist resume position. Generated
    /// once per PlayerViewController instance and passed in every report.
    private let playSessionId = UUID().uuidString

    init(streamURL: URL, itemId: String?, title: String, startPositionTicks: Int64) {
        self.streamURL = streamURL
        self.itemId = itemId
        self.mediaTitle = title
        self.startPositionTicks = startPositionTicks
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        // AVPlayerViewController defaults to renegotiating the HDMI signal to
        // match each video's frame rate / dynamic range — a display mode
        // switch that blanks the screen for seconds on projectors ("source
        // searching") before every playback. Play in the UI's display mode
        // instead, like custom-player apps do.
        appliesPreferredDisplayCriteriaAutomatically = false
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Configure with chapter data from a JellyfinItem
    func configureChapters(from item: JellyfinItem) {
        guard let chs = item.chapters, !chs.isEmpty else { return }
        self.chapters = chs
        self.totalDurationSeconds = item.runTimeTicks.map { Double($0) / 10_000_000.0 }

        // Find intro chapter
        for (i, ch) in chs.enumerated() {
            let name = ch.name?.lowercased() ?? ""
            if name.contains("intro") {
                introStartSeconds = ch.startSeconds
                // Intro ends at the next chapter
                if i + 1 < chs.count {
                    introEndSeconds = chs[i + 1].startSeconds
                }
            }
            if name.contains("credit") {
                creditsStartSeconds = ch.startSeconds
            }
        }

        Log.debug(.player, "Chapters: intro=\(introStartSeconds ?? -1)-\(introEndSeconds ?? -1), credits=\(creditsStartSeconds ?? -1)")
    }

    /// Set the next episode for auto-play
    func setNextEpisode(_ episode: JellyfinItem?) {
        self.nextEpisode = episode
    }

    /// Item backing the system info panel (swipe down during playback):
    /// synopsis, episode context, and artwork.
    private var infoItem: JellyfinItem?

    func configureInfoPanel(from item: JellyfinItem) {
        self.infoItem = item
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupOverlayButtons()
        setupPlayer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPlayback()
    }

    /// Safety net: if the controller is torn down through an unexpected path
    /// (without viewWillDisappear), make sure timers and the KVO observer don't
    /// outlive us and fire into freed state.
    deinit {
        reportTimer?.invalidate()
        positionTimer?.invalidate()
        statusObserver?.invalidate()
    }

    /// Consume Menu in BOTH phases (the system exit hooks `pressesEnded`) so
    /// it dismisses the player instead of bubbling to the system or changing
    /// tabs underneath us. Action runs on release.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) { return }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            // If the Up Next card is up, Menu dismisses the card (cancels
            // auto-advance) and returns to the credits, not out of the player.
            if upNextCard != nil {
                nextEpisodeShown = false
                hideUpNextCard()
                setNeedsFocusUpdate()
                return
            }
            dismiss(animated: true)
            return
        }
        super.pressesEnded(presses, with: event)
    }

    // MARK: - Overlay Buttons

    private func setupOverlayButtons() {
        // Skip Intro button (Next Episode is handled by the Up Next card).
        configureOverlayButton(skipIntroButton, title: "Skip Intro", icon: "forward.fill")
        skipIntroButton.addTarget(self, action: #selector(skipIntroTapped), for: .primaryActionTriggered)
        view.addSubview(skipIntroButton)

        NSLayoutConstraint.activate([
            skipIntroButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
            skipIntroButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -120)
        ])
    }

    private func configureOverlayButton(_ button: UIButton, title: String, icon: String) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.alpha = 0
        button.isHidden = true

        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: icon)
        config.imagePadding = 10
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 28, bottom: 16, trailing: 28)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)
        button.configuration = config

        // Same focus language as the rest of the app: dark glass at rest,
        // solid white when the engine lands on it.
        button.configurationUpdateHandler = { btn in
            guard var config = btn.configuration else { return }
            let focused = btn.isFocused
            config.baseForegroundColor = focused ? .black : .white
            config.baseBackgroundColor = focused ? .white : UIColor(white: 0.12, alpha: 0.85)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
                var attr = attr
                attr.font = AppTheme.font(24, weight: .semibold)
                attr.foregroundColor = focused ? .black : .white
                return attr
            }
            btn.configuration = config
            btn.transform = focused ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
        }
    }

    // MARK: - Setup

    private func setupPlayer() {
        // Redacted: the stream URL carries the Jellyfin api_key (and, for IPTV,
        // in-path credentials) — never log it raw.
        Log.info(.player, "Loading: \(Log.url(streamURL))")

        let asset = AVURLAsset(url: streamURL)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 5

        statusObserver = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            // KVO fires on an arbitrary queue; beginPlayback/showError touch
            // UIKit, so hop to main explicitly.
            let status = item.status
            let errorText = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                switch status {
                case .readyToPlay:
                    Log.info(.player, "Ready to play")
                    self?.beginPlayback()
                case .failed:
                    Log.error(.player, "Failed: \(errorText ?? "unknown")")
                    self?.showError(errorText ?? "Failed to load media")
                default:
                    break
                }
            }
        }

        let avPlayer = AVPlayer(playerItem: playerItem)
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        player = avPlayer

        playerItem.externalMetadata = buildMetadata()

        // Artwork loads async; append it to the info panel when it lands.
        if let info = infoItem {
            let artworkURL = info.bestPosterURL
            Task { [weak self, weak playerItem] in
                guard let image = await ImageLoader.shared.loadImage(from: artworkURL),
                      let data = image.jpegData(compressionQuality: 0.85),
                      let self, let playerItem else { return }
                let art = AVMutableMetadataItem()
                art.identifier = .commonIdentifierArtwork
                art.value = data as NSData
                art.dataType = kCMMetadataBaseDataType_JPEG as String
                playerItem.externalMetadata = self.buildMetadata() + [art]
            }
        }
    }

    /// Title, episode context, and synopsis for the system info panel — the
    /// pane premium apps never leave empty.
    private func buildMetadata() -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = mediaTitle as NSString
        items.append(title)

        if let info = infoItem {
            if let overview = info.overview, !overview.isEmpty {
                let desc = AVMutableMetadataItem()
                desc.identifier = .commonIdentifierDescription
                desc.value = overview as NSString
                items.append(desc)
            }
            if info.type == "Episode", let series = info.seriesName {
                let subtitle = AVMutableMetadataItem()
                subtitle.identifier = .iTunesMetadataTrackSubTitle
                subtitle.value = series as NSString
                items.append(subtitle)
            }
        }
        return items
    }

    // MARK: - Playback

    private func beginPlayback() {
        if startPositionTicks > 0 {
            let seconds = Double(startPositionTicks) / 10_000_000.0
            player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 1000)) { [weak self] _ in
                self?.player?.play()
            }
        } else {
            player?.play()
        }

        if let itemId {
            let sid = playSessionId
            let ticks = startPositionTicks
            Task {
                await JellyfinAPI.shared.reportPlaybackStart(
                    itemId: itemId, positionTicks: ticks, playSessionId: sid
                )
            }
        }

        reportTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.reportProgress()
        }

        // Monitor position for skip intro / next episode
        positionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkPosition()
        }
    }

    /// True once the final Stopped report has been sent. `playNext()` calls
    /// `stopPlayback()` directly and then dismisses, whose viewWillDisappear
    /// calls it again — without the guard, Stopped was reported twice and
    /// every listener (Home resume row, alive detail pages) refetched twice.
    private var didReportStop = false

    private func stopPlayback() {
        reportTimer?.invalidate()
        reportTimer = nil
        positionTimer?.invalidate()
        positionTimer = nil
        statusObserver?.invalidate()
        player?.pause()

        guard !didReportStop else { return }
        didReportStop = true

        if let itemId {
            let ticks = currentPositionTicks()
            let sid = playSessionId
            Log.debug(.player, "Stop \(itemId) at \(ticks / 10_000_000)s")
            Task {
                await JellyfinAPI.shared.reportPlaybackStopped(
                    itemId: itemId, positionTicks: ticks, playSessionId: sid
                )
                await MainActor.run {
                    NotificationCenter.default.post(
                        name: .playbackStateChanged,
                        object: nil,
                        userInfo: ["itemId": itemId]
                    )
                }
            }
        }
    }

    private func reportProgress() {
        guard let itemId else { return }
        let ticks = currentPositionTicks()
        let isPaused = player?.rate == 0
        let sid = playSessionId
        Task {
            await JellyfinAPI.shared.reportPlaybackProgress(
                itemId: itemId, positionTicks: ticks, isPaused: isPaused, playSessionId: sid
            )
        }
    }

    private func currentPositionTicks() -> Int64 {
        guard let time = player?.currentTime(), time.seconds.isFinite else { return 0 }
        return Int64(time.seconds * 10_000_000)
    }

    // MARK: - Position Monitoring

    private func checkPosition() {
        guard let time = player?.currentTime(), time.seconds.isFinite else { return }
        let pos = time.seconds

        // Skip Intro: show when we're in the intro chapter
        if let introStart = introStartSeconds, let introEnd = introEndSeconds {
            if pos >= introStart && pos < introEnd && !skipIntroShown {
                showButton(skipIntroButton)
                skipIntroShown = true
            } else if (pos < introStart || pos >= introEnd) && skipIntroShown {
                hideButton(skipIntroButton)
                skipIntroShown = false
            }
        }

        // Next Episode: show during credits or last 90 seconds
        if nextEpisode != nil {
            let inCredits: Bool
            if let creditsStart = creditsStartSeconds {
                inCredits = pos >= creditsStart
            } else if let total = totalDurationSeconds, total > 0 {
                inCredits = pos >= total - 90
            } else if let duration = player?.currentItem?.duration.seconds, duration.isFinite, duration > 0 {
                inCredits = pos >= duration - 90
            } else {
                inCredits = false
            }

            if inCredits && !nextEpisodeShown {
                showUpNextCard()
                nextEpisodeShown = true
            } else if !inCredits && nextEpisodeShown {
                hideUpNextCard()
                nextEpisodeShown = false
            }
        }
    }

    // MARK: - Up Next Card

    private func showUpNextCard() {
        guard upNextCard == nil, let next = nextEpisode else { return }
        let card = UpNextCardView(episode: next)
        card.onPlay = { [weak self] in self?.playNext() }
        view.addSubview(card)
        NSLayoutConstraint.activate([
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -100)
        ])
        upNextCard = card

        // Slide + fade in, then start the auto-advance countdown.
        card.alpha = 0
        card.transform = CGAffineTransform(translationX: 0, y: 30)
        UIView.animate(withDuration: Motion.standard) {
            card.alpha = 1
            card.transform = .identity
        }
        card.startCountdown(seconds: 12)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func hideUpNextCard() {
        guard let card = upNextCard else { return }
        card.stopCountdown()
        upNextCard = nil
        UIView.animate(withDuration: Motion.quick, animations: {
            card.alpha = 0
            card.transform = CGAffineTransform(translationX: 0, y: 30)
        }, completion: { _ in card.removeFromSuperview() })
    }

    private func playNext() {
        guard let next = nextEpisode else { return }
        stopPlayback()
        dismiss(animated: true) { [weak self] in
            self?.onPlayNextEpisode?(next)
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let card = upNextCard { return [card] }
        return super.preferredFocusEnvironments
    }

    // MARK: - Button Actions

    @objc private func skipIntroTapped() {
        guard let introEnd = introEndSeconds else { return }
        player?.seek(to: CMTime(seconds: introEnd, preferredTimescale: 1000))
        hideButton(skipIntroButton)
        skipIntroShown = false
    }

    // MARK: - Button Animation

    private func showButton(_ button: UIButton) {
        button.isHidden = false
        button.transform = CGAffineTransform(translationX: 0, y: 24)
        UIView.animate(withDuration: 0.5, delay: 0,
                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3,
                       options: [.allowUserInteraction]) {
            button.alpha = 1
            button.transform = .identity
        }
    }

    private func hideButton(_ button: UIButton) {
        UIView.animate(withDuration: 0.3, delay: 0,
                       options: [.curveEaseIn, .allowUserInteraction]) {
            button.alpha = 0
            button.transform = CGAffineTransform(translationX: 0, y: 24)
        } completion: { _ in
            button.isHidden = true
            button.transform = .identity
        }
    }

    // MARK: - Error

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "Playback Error", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.dismiss(animated: true)
        })
        present(alert, animated: true)
    }
}
