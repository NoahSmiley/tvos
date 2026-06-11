import UIKit
import AVKit
import MediaPlayer

/// Live TV player with channel surf overlay.
///
/// Deliberately NOT an AVPlayerViewController: the system player routes
/// play/pause through MediaRemote straight to its own transport — which
/// refuses to pause strictly-live streams — and no UIKit layer (presses,
/// gestures, even the window) ever sees the button. Owning the player
/// means the press arrives here like any other, and pause is simply ours.
final class LiveTVPlayerViewController: UIViewController {

    /// One player for the whole app. VOD mode drives the same chrome —
    /// control bar, scrubber, panels, pause — from a file URL with a
    /// duration timeline, Jellyfin reporting, skip intro and up next.
    struct VodConfig {
        let url: URL
        let itemId: String?
        let title: String
        let startPositionTicks: Int64
        let item: JellyfinItem?
        let nextEpisode: JellyfinItem?
        let onPlayNext: ((JellyfinItem) -> Void)?
    }

    private let vod: VodConfig?
    var isLive: Bool { vod == nil }

    private var player: AVPlayer?
    private let videoView = LiveVideoView()
    /// The player has no buttons, and an unfocusable fullscreen modal leaves
    /// FOCUS ON THE PAGE BEHIND IT — every remote press then routes through
    /// that hidden chain and never reaches this controller. The invisible
    /// anchor gives the focus engine a home inside the player.
    private let focusAnchor = FocusAnchorView()
    private let spinner = PrimeSpinner()

    private var currentStream: XtreamStream
    private let channels: [XtreamStream] // all channels in current category
    private let cleanName: (XtreamStream) -> String

    private var statusObserver: NSKeyValueObservation?
    /// In-flight "now playing" lookup — cancelled on every channel switch so
    /// a slow response for the previous channel can't overwrite the label.
    private var epgTask: Task<Void, Never>?

    // Channel surf overlay
    private let surfOverlay = UIView()
    private let surfStack = UIStackView()
    private let surfScroll = UIScrollView()
    private let channelInfoLabel = UILabel()
    private let nowPlayingInfoLabel = UILabel()
    private var surfTimer: Timer?
    private var isSurfVisible = false
    private var currentChannelIndex: Int
    /// Where you were before the last switch — play/pause snaps back to it
    /// (the Sky "last channel" button / Channels double-press pattern).
    private var lastChannelIndex: Int?

    var onChannelChanged: ((XtreamStream) -> Void)?
    /// Fired when the player leaves the screen — the page re-seeds its
    /// billboard to the channel just watched.
    var onDismiss: (() -> Void)?

    // Quality verification: live decoder measurements drive the Quality
    // info tab, the Feeds tab offers the provider's other quality variants
    // of this channel, and the pill flashes the verified numbers per tune.
    private let qualityMonitor = StreamQualityMonitor()
    private var qualityPanel: QualityInfoViewController?
    private var feedsPanel: FeedsInfoViewController?
    private let verifyPill = UILabel()
    private var pillTimer: Timer?
    private var pillVerifiedStreamId = -1
    /// Auto-picked tunes may self-correct: when the decoder proves the feed
    /// worse than its label and a better-ranked feed exists, advance to it
    /// (bounded per channel so two liars can't ping-pong forever). Explicit
    /// user picks are never overridden.
    private var wasAutoPicked = true
    private var autoAdvancesLeft = 2

    init(vod: VodConfig) {
        self.vod = vod
        self.currentStream = XtreamStream(name: vod.title, streamId: -1, streamIcon: nil,
                                          categoryId: nil, epgChannelId: nil,
                                          tvArchive: 0, tvArchiveDuration: nil)
        self.channels = []
        self.cleanName = { $0.name }
        self.currentChannelIndex = 0
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    init(stream: XtreamStream, channels: [XtreamStream], cleanName: @escaping (XtreamStream) -> String) {
        self.vod = nil
        self.currentStream = stream
        self.channels = channels
        self.cleanName = cleanName
        // The played stream may be a quality variant that isn't in the
        // lineup list — fall back to matching by base name so the surf strip
        // still highlights the right channel.
        self.currentChannelIndex = channels.firstIndex(where: { $0.streamId == stream.streamId })
            ?? channels.firstIndex(where: { ChannelNames.base($0.name) == ChannelNames.base(stream.name) })
            ?? 0
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        videoView.frame = view.bounds
        videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoView.playerLayer.videoGravity = .resizeAspect
        view.addSubview(videoView)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        focusAnchor.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(focusAnchor)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            focusAnchor.widthAnchor.constraint(equalToConstant: 2),
            focusAnchor.heightAnchor.constraint(equalToConstant: 2),
            focusAnchor.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            focusAnchor.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        setupSurfOverlay()
        setupQualityPanels()
        if let vod { loadVod(vod) } else { loadStream(currentStream) }
        setupGestures()
        setupVodExtras()

        #if DEBUG
        if ProcessInfo.processInfo.environment["PRIME_TEST_PAUSE"] == "1" {
            // Simulate a real press: several delivery channels in quick
            // succession. The debounce must collapse them to ONE toggle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                Perf.mark("TEST pause fire x3"); self?.playPausePressed()
                self?.playPausePressed(); self?.playPausePressed()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 16) { [weak self] in
                Perf.mark("TEST resume fire x2"); self?.playPausePressed(); self?.playPausePressed()
            }
        }
        #endif
    }

    /// Wall-clock when the user paused; drives catch-up resume.
    private var pausedAtWallClock: Date?

    private var lastPlayPauseAt = Date.distantPast

    @objc func playPausePressed() {
        // One physical press can be delivered through several channels
        // (UIKit press, window sendEvent, MediaRemote command). Without
        // dedup they each toggle — pause then instant resume, which reads
        // as the button doing nothing. First channel wins; echoes ignored.
        guard Date().timeIntervalSince(lastPlayPauseAt) > 0.35 else { return }
        lastPlayPauseAt = Date()
        guard let player else { return }
        if player.timeControlStatus != .paused {
            pausedAtWallClock = Date()
            player.pause()
            Perf.mark("live PAUSED")
            showPill("  PAUSED  ", autoHide: false)
            showSurf(withStrip: false)
            surfTimer?.invalidate()   // bar stays up while paused
            return
        }
        let gap = pausedAtWallClock.map { Date().timeIntervalSince($0) } ?? 0
        // Short pause: resume inside AVPlayer's buffered live window.
        // Long pause on an archived channel: reconnect via the provider's
        // catch-up stream from the paused moment — real unlimited pause.
        if isLive, gap > 25, currentStream.hasArchive, let pausedAt = pausedAtWallClock,
           let url = XtreamAPI.shared.timeshiftURL(
               streamId: currentStream.streamId,
               start: pausedAt.addingTimeInterval(-5),
               durationMinutes: 240) {
            Perf.mark("live RESUME via catch-up, gap=\(Int(gap))s")
            showPill("  RESUMING WHERE YOU PAUSED  ")
            timeshiftAnchor = pausedAt.addingTimeInterval(-5)
            let item = AVPlayerItem(url: url)
            statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                if item.status == .readyToPlay {
                    Task { @MainActor in self?.player?.play() }
                }
            }
            qualityMonitor.attach(to: item)
            player.replaceCurrentItem(with: item)
        } else {
            Perf.mark("live RESUME in-buffer, gap=\(Int(gap))s")
            hideVerifyPill()
            player.play()
        }
        pausedAtWallClock = nil
        refreshControlBar()
        scheduleSurfHide()
    }

    /// Third route for the pause button: when tvOS decides the press is a
    /// "media command" it goes through MediaRemote, not UIKit — registering
    /// with MPRemoteCommandCenter catches that path too.
    private var remoteTargets: [Any] = []

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.isEnabled = true
        remoteTargets.append(center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPausePressed() }
            return .success
        })
        // play/pause are SEMANTIC, not toggles — when the same physical
        // press also arrives as a UIKit event, the state check makes the
        // second delivery a no-op instead of an un-pause.
        center.playCommand.isEnabled = true
        remoteTargets.append(center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.player?.timeControlStatus == .paused { self?.playPausePressed() }
            }
            return .success
        })
        center.pauseCommand.isEnabled = true
        remoteTargets.append(center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.player?.timeControlStatus != .paused { self?.playPausePressed() }
            }
            return .success
        })
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let center = MPRemoteCommandCenter.shared()
        for (command, target) in zip([center.togglePlayPauseCommand, center.playCommand, center.pauseCommand], remoteTargets) {
            command.removeTarget(target)
        }
        remoteTargets.removeAll()
        surfTimer?.invalidate()
        barTimer?.invalidate()
        epgTask?.cancel()
        statusObserver?.invalidate()
        qualityMonitor.detach()
        pillTimer?.invalidate()
        liveClockTimer?.invalidate()
        scanTimer?.invalidate()
        positionTimer?.invalidate()
        reportTimer?.invalidate()
        player?.pause()
        if let itemId = vod?.itemId, !didReportStop {
            didReportStop = true
            let ticks = currentTicks()
            let sid = playSessionId
            Task {
                await JellyfinAPI.shared.reportPlaybackStopped(itemId: itemId, positionTicks: ticks, playSessionId: sid)
                await MainActor.run { NotificationCenter.default.post(name: .playbackStateChanged, object: nil) }
            }
        }
        onDismiss?()
    }

    /// Consume the Menu press so it dismisses the player instead of bubbling
    /// up to RootViewController and changing tabs underneath us. Play/Pause
    /// passes through to AVPlayerViewController so live TV pauses natively —
    /// AVPlayer buffers the HLS window, so pause/resume works for as long as
    /// the provider's live window allows.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            if press.type == .menu {
                // Menu peels ONE layer at a time: panel, scrub-in-progress,
                // bar, then — and only then — the player itself.
                if isPanelVisible {
                    hidePanel()
                    return
                }
                if scrubBase != nil || abs(pendingScrub) > 1 {
                    // Cancel a half-made scrub: resume where you were.
                    pendingScrub = 0
                    scrubBase = nil
                    scanTimer?.invalidate()
                    glideActive = false
                    player?.play()
                    refreshControlBar()
                    scheduleSurfHide()
                    return
                }
                if isSurfVisible {
                    hideSurf()
                    return
                }
                dismiss(animated: true)
                return
            }
            if press.type == .playPause {
                playPausePressed()
                return
            }
            if press.type == .select, !isSurfVisible, !isPanelVisible {
                showSurf(withStrip: false)
                return
            }
            if press.type == .select, scrubberFocused {
                playPausePressed()
                return
            }
            if press.type == .leftArrow || press.type == .rightArrow,
               isSurfVisible, !stripVisible, scrubberFocused {
                arrowPressed(direction: press.type == .rightArrow ? 1 : -1)
                return
            }
            // DOWN with no bar summons it; DOWN from the scrubber routes
            // focus into the chip row (the geometric search won't).
            if press.type == .downArrow, !isPanelVisible, !stripVisible, !isSurfVisible {
                showSurf(withStrip: false)
                return
            }
            if press.type == .downArrow, scrubberFocused {
                wantChipsFocus = true
                setNeedsFocusUpdate()
                updateFocusIfNeeded()
                surfTimer?.invalidate()
                scheduleSurfHide()
                return
            }
            // UP from the chips returns to the scrubber.
            if press.type == .upArrow, chipsFocused {
                wantChipsFocus = false
                if isPanelVisible { hidePanel() }
                setNeedsFocusUpdate()
                updateFocusIfNeeded()
                return
            }
            // UP from the scrubber: consume — there is nothing above it,
            // and surprising the user with the channel strip was worse.
            if press.type == .upArrow, scrubberFocused, !isPanelVisible {
                return
            }
            if press.type == .upArrow, !isPanelVisible, !isSurfVisible {
                showSurf()
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }

    // MARK: - VOD mode

    private let playSessionId = UUID().uuidString
    private var reportTimer: Timer?
    private var positionTimer: Timer?
    private var didReportStop = false
    private var introStart: Double?
    private var introEnd: Double?
    private var creditsStart: Double?
    private let skipIntroButton = FocusableButton()
    private var skipIntroSuppressedUntil = Date.distantPast
    private var upNextCard: UpNextCardView?
    private var upNextShown = false

    private func loadVod(_ vod: VodConfig) {
        let item = AVPlayerItem(asset: AVURLAsset(url: vod.url))
        item.preferredForwardBufferDuration = 5

        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            Task { @MainActor in
                guard let self else { return }
                if status == .readyToPlay {
                    if vod.startPositionTicks > 0 {
                        let seconds = Double(vod.startPositionTicks) / 10_000_000
                        self.player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
                    }
                    self.player?.play()
                    self.startVodReporting()
                }
                if status != .unknown { self.spinner.stopAnimating() }
            }
        }

        qualityMonitor.attach(to: item)
        qualityPanel?.update(claimed: vod.item.flatMap { ClaimedQuality.from(item: $0) })

        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        player = avPlayer
        videoView.playerLayer.player = avPlayer
        spinner.startAnimating()

        channelInfoLabel.text = vod.title
        nowPlayingInfoLabel.text = ""

        if let chapters = vod.item?.chapters {
            for (i, ch) in chapters.enumerated() {
                let name = ch.name?.lowercased() ?? ""
                if name.contains("intro") {
                    introStart = ch.startSeconds
                    if i + 1 < chapters.count { introEnd = chapters[i + 1].startSeconds }
                }
                if name.contains("credit") { creditsStart = ch.startSeconds }
            }
        }
    }

    private func setupVodExtras() {
        guard !isLive else { return }
        skipIntroButton.style(title: "Skip Intro", icon: "forward.fill", isPrimary: false)
        skipIntroButton.alpha = 0
        skipIntroButton.isHidden = true
        skipIntroButton.translatesAutoresizingMaskIntoConstraints = false
        skipIntroButton.addTarget(self, action: #selector(skipIntroTapped), for: .primaryActionTriggered)
        view.addSubview(skipIntroButton)
        NSLayoutConstraint.activate([
            skipIntroButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
            skipIntroButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -90)
        ])
        positionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkVodPosition()
        }
    }

    private func startVodReporting() {
        guard let itemId = vod?.itemId, reportTimer == nil else { return }
        let sid = playSessionId
        let ticks = vod?.startPositionTicks ?? 0
        Task { await JellyfinAPI.shared.reportPlaybackStart(itemId: itemId, positionTicks: ticks, playSessionId: sid) }
        reportTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self, let itemId = self.vod?.itemId else { return }
            let pos = self.currentTicks()
            let paused = self.player?.rate == 0
            Task { await JellyfinAPI.shared.reportPlaybackProgress(itemId: itemId, positionTicks: pos, isPaused: paused, playSessionId: sid) }
        }
    }

    private func currentTicks() -> Int64 {
        guard let t = player?.currentTime().seconds, t.isFinite else { return 0 }
        return Int64(t * 10_000_000)
    }

    private func checkVodPosition() {
        guard let pos = player?.currentTime().seconds, pos.isFinite else { return }
        if let start = introStart, let end = introEnd {
            let inIntro = pos >= start && pos < end && Date() >= skipIntroSuppressedUntil
            if inIntro, skipIntroButton.isHidden {
                skipIntroButton.isHidden = false
                UIView.animate(withDuration: 0.3) { self.skipIntroButton.alpha = 1 }
                setNeedsFocusUpdate(); updateFocusIfNeeded()
            } else if !inIntro, !skipIntroButton.isHidden {
                hideSkipIntro()
            }
        }
        if let next = vod?.nextEpisode, !upNextShown {
            let duration = player?.currentItem?.duration.seconds ?? 0
            let inCredits = creditsStart.map { pos >= $0 }
                ?? (duration.isFinite && duration > 0 && pos >= duration - 90)
            if inCredits {
                upNextShown = true
                let card = UpNextCardView(episode: next)
                card.onPlay = { [weak self] in
                    guard let self, let onPlayNext = self.vod?.onPlayNext else { return }
                    self.dismiss(animated: true) { onPlayNext(next) }
                }
                card.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(card)
                NSLayoutConstraint.activate([
                    card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
                    card.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -90)
                ])
                upNextCard = card
                card.startCountdown()
                setNeedsFocusUpdate(); updateFocusIfNeeded()
            }
        }
    }

    private func hideSkipIntro() {
        UIView.animate(withDuration: 0.3, animations: { self.skipIntroButton.alpha = 0 }) { _ in
            self.skipIntroButton.isHidden = true
        }
    }

    @objc private func skipIntroTapped() {
        guard let end = introEnd else { return }
        skipIntroSuppressedUntil = Date().addingTimeInterval(5)
        hideSkipIntro()
        player?.pause()
        player?.seek(to: CMTime(seconds: end + 0.5, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            self?.player?.play()
        }
    }

    // MARK: - Stream Loading

    private func loadStream(_ stream: XtreamStream) {
        currentStream = stream
        // Variants aren't registered by the page; register here so the
        // guide store can answer now-playing via the shared channel id.
        EPGStore.shared.register(streams: [stream])
        player?.pause()
        statusObserver?.invalidate()

        guard let url = XtreamAPI.shared.streamURL(for: stream.streamId) else { return }

        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)

        statusObserver = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            // KVO callbacks arrive on an arbitrary thread; AVPlayer control
            // belongs on main (matches PlayerViewController's observer).
            let status = item.status
            Task { @MainActor in
                guard let self else { return }
                if status == .readyToPlay {
                    // Stable behind-live anchor: wall clock at join, played
                    // content integrated from here by our own timer.
                    self.liveJoinWall = Date()
                    self.liveJoinPosition = item.currentTime().seconds
                    self.playedSeconds = 0
                    self.player?.play()
                }
                if status != .unknown { self.spinner.stopAnimating() }
            }
        }

        // Re-verify every tune: claim comes from the channel's name tag,
        // truth comes from the decoder a few seconds later.
        qualityMonitor.attach(to: playerItem)
        qualityPanel?.update(claimed: .from(liveStreamName: stream.name))
        pillVerifiedStreamId = -1
        hideVerifyPill()
        refreshFeedsPanel()

        if player == nil {
            player = AVPlayer(playerItem: playerItem)
        } else {
            player?.replaceCurrentItem(with: playerItem)
        }
        videoView.playerLayer.player = player
        spinner.startAnimating()
        startLiveClock()

        // Update channel info on overlay
        pendingScrub = 0
        scrubBase = nil
        timeshiftAnchor = nil
        currentProgram = nil
        channelInfoLabel.text = cleanName(stream)
        nowPlayingInfoLabel.text = "Loading..."

        epgTask?.cancel()
        if let program = currentEPGProgram() {
            // Guide store answers instantly — no per-zap network.
            applyNowPlaying(program)
        } else {
            epgTask = Task { [weak self] in
                let entry = await XtreamAPI.shared.getCurrentProgram(streamId: stream.streamId)
                // Re-check both cancellation and that we're still on this
                // channel — rapid surfing must not cross-label channels.
                guard let self, !Task.isCancelled,
                      self.currentStream.streamId == stream.streamId else { return }
                if let entry {
                    EPGStore.shared.mergeFallback(streamId: stream.streamId, entries: [entry])
                }
                if let program = EPGStore.shared.current(forStream: stream.streamId) {
                    self.applyNowPlaying(program)
                } else {
                    self.nowPlayingInfoLabel.text = "Live"
                }
            }
        }
    }

    private func applyNowPlaying(_ program: LiveProgram) {
        currentProgram = program
        var text = program.title
        if let mins = program.minutesRemaining {
            text += " · \(mins)m left"
        }
        nowPlayingInfoLabel.text = text
        // YouTube TV emphasis: the SHOW leads, the channel annotates.
        nowPlayingInfoLabel.font = AppTheme.font(34, weight: .bold)
        nowPlayingInfoLabel.textColor = .white
        channelInfoLabel.font = AppTheme.font(22, weight: .semibold)
        channelInfoLabel.textColor = UIColor(white: 0.6, alpha: 1)
    }

    // MARK: - Quality verification

    private func setupQualityPanels() {
        let quality = QualityInfoViewController(claimed: .from(liveStreamName: currentStream.name))
        let feeds = FeedsInfoViewController(currentStreamId: currentStream.streamId)
        feeds.onPick = { [weak self] feed in
            // Same channel, different provider feed — retune without touching
            // surf position or recents; the monitor re-verifies the new feed,
            // and the pick is remembered for future tunes of this channel.
            guard let self else { return }
            ChannelFeedPreference.set(streamId: feed.stream.streamId,
                                      forBase: self.currentStream.name)
            self.wasAutoPicked = false
            self.loadStream(feed.stream)
        }
        feeds.onAuto = { [weak self] in
            guard let self else { return }
            ChannelFeedPreference.clear(forBase: self.currentStream.name)
            self.wasAutoPicked = true
            self.autoAdvancesLeft = 2
            let best = ChannelFeedPreference.resolve(self.currentStream,
                                                     catalog: XtreamAPI.shared.cachedCatalog())
            if best.streamId != self.currentStream.streamId {
                self.loadStream(best)
            } else {
                self.refreshFeedsPanel()
            }
        }
        qualityPanel = quality
        feedsPanel = feeds
        setupInfoPanel(quality: quality, feeds: feeds)

        qualityMonitor.onUpdate = { [weak self] measured in
            self?.qualityPanel?.apply(measured)
            self?.handleMeasurement(measured)
        }

        verifyPill.font = AppTheme.font(20, weight: .semibold)
        verifyPill.textColor = .white
        verifyPill.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        verifyPill.layer.cornerRadius = 10
        verifyPill.layer.masksToBounds = true
        verifyPill.layer.borderWidth = 1
        verifyPill.layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        verifyPill.textAlignment = .center
        verifyPill.alpha = 0
        verifyPill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(verifyPill)
        NSLayoutConstraint.activate([
            verifyPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            verifyPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -40),
            verifyPill.heightAnchor.constraint(equalToConstant: 52)
        ])
    }

    // MARK: - Info panel (Quality / Feeds)

    private let panelContainer = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let panelContent = UIView()
    private let qualityTab = FocusableButton()
    private let feedsTab = FocusableButton()
    private let tracksTab = FocusableButton()
    private let tracksPanel = MediaTracksViewController()
    private var isPanelVisible = false

    private func setupInfoPanel(quality: QualityInfoViewController, feeds: FeedsInfoViewController) {
        panelContainer.translatesAutoresizingMaskIntoConstraints = false
        panelContainer.alpha = 0
        panelContainer.isHidden = true
        view.addSubview(panelContainer)
        // Bottom sheet riding above the control bar — selecting a chip
        // expands its content in place, no trip to the top of the screen.
        NSLayoutConstraint.activate([
            panelContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -190),
            panelContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panelContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panelContainer.heightAnchor.constraint(equalToConstant: 470)
        ])

        panelContent.translatesAutoresizingMaskIntoConstraints = false
        panelContainer.contentView.addSubview(panelContent)

        NSLayoutConstraint.activate([
            panelContent.topAnchor.constraint(equalTo: panelContainer.contentView.topAnchor, constant: 24),
            panelContent.leadingAnchor.constraint(equalTo: panelContainer.contentView.leadingAnchor),
            panelContent.trailingAnchor.constraint(equalTo: panelContainer.contentView.trailingAnchor),
            panelContent.bottomAnchor.constraint(equalTo: panelContainer.contentView.bottomAnchor)
        ])

        for child in [quality, feeds, tracksPanel] as [UIViewController] {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            panelContent.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: panelContent.topAnchor),
                child.view.leadingAnchor.constraint(equalTo: panelContent.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: panelContent.trailingAnchor),
                child.view.bottomAnchor.constraint(equalTo: panelContent.bottomAnchor)
            ])
            child.didMove(toParent: self)
        }
        feeds.view.isHidden = true
        tracksPanel.view.isHidden = true
    }

    /// Chips toggle their own sheet: same chip closes, another switches.
    private var visiblePanelChip: FocusableButton?

    /// Record the program on screen into the virtual DVR (provider
    /// catch-up backed) — the half-hour clock block stands in when the
    /// guide has no data.
    @objc private func recordChipTapped() {
        guard let item = player?.currentItem else { return }
        let watching = Date().addingTimeInterval(-stableBehindLive(item: item))
        guard let program = currentEPGProgram() ?? Self.clockBlockProgram(at: watching) else { return }
        if DVRStore.isRecorded(streamId: currentStream.streamId, start: program.start) {
            showPill("  ALREADY RECORDED  ")
            return
        }
        DVRStore.add(stream: currentStream, program: program)
        showPill("  RECORDED · \(program.title.isEmpty ? "THIS BLOCK" : program.title.uppercased())  ")
    }

    @objc private func qualityChipTapped() { toggleChipPanel(qualityChip) { self.showQualityTab() } }
    @objc private func feedsChipTapped() { toggleChipPanel(feedsChip) { self.showFeedsTab() } }
    @objc private func tracksChipTapped() { toggleChipPanel(tracksChip) { self.showTracksTab() } }

    private func toggleChipPanel(_ chip: FocusableButton, _ select: () -> Void) {
        if isPanelVisible, visiblePanelChip === chip {
            hidePanel()
            return
        }
        visiblePanelChip = chip
        select()
        showPanel()
        surfTimer?.invalidate()
    }

    @objc private func showQualityTab() {
        qualityPanel?.view.isHidden = false
        feedsPanel?.view.isHidden = true
        tracksPanel.view.isHidden = true
    }

    @objc private func showFeedsTab() {
        qualityPanel?.view.isHidden = true
        feedsPanel?.view.isHidden = false
        tracksPanel.view.isHidden = true
    }

    @objc private func showTracksTab() {
        qualityPanel?.view.isHidden = true
        feedsPanel?.view.isHidden = true
        tracksPanel.view.isHidden = false
        tracksPanel.reload(player: player)
    }

    private func showPanel() {
        guard !isPanelVisible else { return }
        isPanelVisible = true
        tracksPanel.reload(player: player)
        surfTimer?.invalidate()
        panelContainer.isHidden = false
        UIView.animate(withDuration: 0.3) { self.panelContainer.alpha = 1 }
    }

    private func hidePanel() {
        guard isPanelVisible else { return }
        isPanelVisible = false
        visiblePanelChip = nil
        UIView.animate(withDuration: 0.3, animations: { self.panelContainer.alpha = 0 }) { _ in
            if !self.isPanelVisible { self.panelContainer.isHidden = true }
        }
        scheduleSurfHide()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let card = upNextCard, card.superview != nil { return [card] }
        if !skipIntroButton.isHidden { return [skipIntroButton] }
        if isSurfVisible, stripVisible { return [surfStack] }
        if isSurfVisible, wantChipsFocus { return [qualityChip] }
        if isSurfVisible { return [scrubberFocus] }
        return [focusAnchor]
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        currentFocusView = context.nextFocusedView
        #if DEBUG
        if ProcessInfo.processInfo.environment["PRIME_BAR_TRACE"] == "1" {
            let from = context.previouslyFocusedView.map { String(describing: type(of: $0)) } ?? "nil"
            let to = context.nextFocusedView.map { String(describing: type(of: $0)) } ?? "nil"
            Perf.mark("focus \(from) -> \(to)")
        }
        #endif
        // Knob visibility tracks scrubber focus; chip browsing holds the bar.
        refreshControlBar()
        if chipsFocused || scrubberFocused {
            surfTimer?.invalidate()
            scheduleSurfHide()
        }
    }

    /// First confirmed measurement per tune: write the decoder's truth to
    /// the ledger, then either flash the verified numbers or — when an
    /// auto-picked feed proves worse than its label and a better-ranked
    /// feed exists — demote it and advance automatically.
    private func handleMeasurement(_ measured: MeasuredQuality) {
        guard measured.hasVideo, let cls = measured.resolutionClass else { return }
        if currentStream.streamId > 0 {
            VerifiedQualityStore.record(streamId: currentStream.streamId, measured)
        }
        guard pillVerifiedStreamId != currentStream.streamId else { return }
        pillVerifiedStreamId = currentStream.streamId
        refreshFeedsPanel()

        let claimedRank = Double(ChannelFeeds.qualityTag(for: currentStream.name).1)
        if isLive, wasAutoPicked, autoAdvancesLeft > 0, measured.feedRank > claimedRank + 0.1 {
            let feeds = ChannelFeeds.variants(of: currentStream,
                                              in: XtreamAPI.shared.cachedCatalog())
            if let better = feeds.first(where: {
                $0.stream.streamId != currentStream.streamId &&
                ($0.effectiveRank < measured.feedRank ||
                 (!$0.isVerified && $0.effectiveRank <= measured.feedRank))
            }) {
                autoAdvancesLeft -= 1
                showPill("  Labeled \(ChannelFeeds.qualityTag(for: currentStream.name).0), measured \(cls) — switching to \(better.displayLabel)  ")
                loadStream(better.stream)
                return
            }
        }

        var text = "  \(cls)"
        if measured.deliveredMbps > 0 { text += String(format: " · %.1f Mb/s", measured.deliveredMbps) }
        text += " · VERIFIED  "
        showPill(text)
    }

    private func showPill(_ text: String, autoHide: Bool = true) {
        verifyPill.text = text
        pillTimer?.invalidate()
        UIView.animate(withDuration: 0.35) { self.verifyPill.alpha = 1 }
        guard autoHide else { return }
        pillTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            self?.hideVerifyPill()
        }
    }

    private func hideVerifyPill() {
        pillTimer?.invalidate()
        UIView.animate(withDuration: 0.35) { self.verifyPill.alpha = 0 }
    }

    /// Quality variants of the current channel from the provider catalog —
    /// served from the in-memory snapshot when present, fetched once if not.
    private func refreshFeedsPanel() {
        guard isLive else {
            feedsPanel?.update(feeds: [], currentStreamId: -1)
            return
        }
        let hasPick = ChannelFeedPreference.saved(forBase: currentStream.name) != nil
        let catalog = XtreamAPI.shared.cachedCatalog()
        if !catalog.isEmpty {
            feedsPanel?.update(feeds: ChannelFeeds.variants(of: currentStream, in: catalog),
                               currentStreamId: currentStream.streamId, hasSavedPick: hasPick)
            return
        }
        feedsPanel?.update(feeds: [], currentStreamId: currentStream.streamId, hasSavedPick: hasPick)
        let stream = currentStream
        Task { [weak self] in
            guard let all = try? await XtreamAPI.shared.getLiveStreams(),
                  let self, self.currentStream.streamId == stream.streamId else { return }
            self.feedsPanel?.update(feeds: ChannelFeeds.variants(of: stream, in: all),
                                    currentStreamId: stream.streamId, hasSavedPick: hasPick)
        }
    }

    // MARK: - Surf Overlay

    // Control-bar additions: progress, clock, live/paused badge.
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidth: NSLayoutConstraint?
    private let knob = UIView()
    private let behindLabel = UILabel()
    private let liveTick = UIView()
    private let liveFill = UIView()
    private let liveWord = UILabel()
    private var liveFillWidth: NSLayoutConstraint?
    private var liveTickX: NSLayoutConstraint?
    private let startTimeLabel = UILabel()
    private let endTimeLabel = UILabel()
    private let scrubberFocus = ScrubberFocusView()
    /// Tracked from didUpdateFocus — UIScreen.main.focusedView returns nil
    /// in some environments, which silently disabled every focus-gated
    /// input path.
    private weak var currentFocusView: UIView?
    private var scrubberFocused: Bool { currentFocusView === scrubberFocus }
    private let chipsRow = UIStackView()
    private let qualityChip = FocusableButton()
    private let feedsChip = FocusableButton()
    private let tracksChip = FocusableButton()
    private let recordChip = FocusableButton()

    private var chipsFocused: Bool {
        currentFocusView?.isDescendant(of: chipsRow) ?? false
    }
    /// Deterministic focus hand-off into the chip row — the geometric
    /// search refuses the scrubber-to-chips walk, so DOWN routes it.
    private var wantChipsFocus = false
    private let trackWidth: CGFloat = 1800
    /// Uncommitted scrub offset in seconds (swipe or arrows while the bar
    /// is up); select commits the seek, anything near zero toggles pause.
    private var pendingScrub: Double = 0
    /// Scrubbing freezes playback and aims against this captured position —
    /// otherwise the playhead drifts forward under the user mid-aim.
    private var scrubBase: Double?
    private let clockLabel = UILabel()
    private let stateBadge = UILabel()
    private var barTimer: Timer?
    private var currentProgram: LiveProgram?
    /// True while the overlay includes the channel strip (swipe-up mode);
    /// select shows the info bar alone.
    private var stripVisible = false

    private func setupSurfOverlay() {
        surfOverlay.alpha = 0
        surfOverlay.isHidden = true

        // Bottom gradient instead of a hard black slab — reads as player
        // chrome, not a menu.
        let gradient = CAGradientLayer()
        gradient.colors = [UIColor.clear.cgColor,
                           UIColor.black.withAlphaComponent(0.72).cgColor,
                           UIColor.black.withAlphaComponent(0.94).cgColor]
        gradient.locations = [0, 0.45, 1]
        gradient.frame = CGRect(x: 0, y: 0, width: 1920, height: 340)
        surfOverlay.layer.insertSublayer(gradient, at: 0)
        surfOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(surfOverlay)

        // Current channel info at top of overlay
        let infoStack = UIStackView()
        infoStack.axis = .vertical
        infoStack.spacing = 4
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(infoStack)

        channelInfoLabel.font = AppTheme.font(32, weight: .bold)
        channelInfoLabel.textColor = .white
        channelInfoLabel.text = cleanName(currentStream)
        infoStack.addArrangedSubview(channelInfoLabel)

        nowPlayingInfoLabel.font = AppTheme.font(22)
        nowPlayingInfoLabel.textColor = UIColor(white: 0.6, alpha: 1)
        nowPlayingInfoLabel.text = "Live"
        infoStack.addArrangedSubview(nowPlayingInfoLabel)

        // Channel strip scroll
        surfScroll.showsHorizontalScrollIndicator = false
        surfScroll.clipsToBounds = false
        surfScroll.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(surfScroll)

        surfStack.axis = .horizontal
        surfStack.spacing = 12
        surfStack.translatesAutoresizingMaskIntoConstraints = false
        surfScroll.addSubview(surfStack)

        progressTrack.backgroundColor = UIColor(white: 1, alpha: 0.18)
        progressTrack.layer.cornerRadius = 2
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(progressTrack)
        progressFill.backgroundColor = AppTheme.accent
        progressFill.layer.cornerRadius = 2
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)

        clockLabel.font = AppTheme.font(26, weight: .semibold)
        clockLabel.textColor = .white
        clockLabel.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(clockLabel)

        stateBadge.font = AppTheme.font(17, weight: .bold)
        stateBadge.textColor = .white
        stateBadge.backgroundColor = AppTheme.liveRed
        stateBadge.textAlignment = .center
        stateBadge.layer.cornerRadius = 5
        stateBadge.layer.masksToBounds = true
        stateBadge.text = "  LIVE  "
        stateBadge.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(stateBadge)

        NSLayoutConstraint.activate([
            progressTrack.leadingAnchor.constraint(equalTo: surfOverlay.leadingAnchor, constant: 60),
            progressTrack.trailingAnchor.constraint(equalTo: surfOverlay.trailingAnchor, constant: -60),
            progressTrack.bottomAnchor.constraint(equalTo: surfOverlay.bottomAnchor, constant: -96),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),

            clockLabel.trailingAnchor.constraint(equalTo: surfOverlay.trailingAnchor, constant: -60),
            clockLabel.bottomAnchor.constraint(equalTo: progressTrack.topAnchor, constant: -18),

            stateBadge.trailingAnchor.constraint(equalTo: clockLabel.leadingAnchor, constant: -16),
            stateBadge.centerYAnchor.constraint(equalTo: clockLabel.centerYAnchor),
            stateBadge.heightAnchor.constraint(equalToConstant: 30)
        ])
        progressWidth = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidth?.isActive = true

        knob.backgroundColor = .white
        knob.layer.cornerRadius = 9
        knob.layer.shadowColor = AppTheme.accent.cgColor
        knob.layer.shadowOpacity = 0.9
        knob.layer.shadowRadius = 8
        knob.layer.shadowOffset = .zero
        knob.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(knob)

        behindLabel.font = AppTheme.font(22, weight: .semibold)
        behindLabel.textColor = AppTheme.accent
        behindLabel.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(behindLabel)

        // YouTube TV grammar: accent fill to YOUR position, dim fill from
        // you to the live boundary, gray for the unaired remainder, and a
        // small LIVE label under the boundary.
        liveFill.backgroundColor = UIColor(white: 1, alpha: 0.28)
        liveFill.layer.cornerRadius = 2
        liveFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(liveFill)

        liveTick.backgroundColor = AppTheme.liveRed
        liveTick.layer.cornerRadius = 1.5
        liveTick.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(liveTick)

        liveWord.text = "LIVE"
        liveWord.font = AppTheme.font(15, weight: .bold)
        liveWord.textColor = AppTheme.liveRed
        liveWord.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(liveWord)

        qualityChip.style(title: "Quality", icon: "checkmark.seal", isPrimary: false)
        feedsChip.style(title: "Feeds", icon: "antenna.radiowaves.left.and.right", isPrimary: false)
        tracksChip.style(title: "Audio", icon: "captions.bubble", isPrimary: false)
        qualityChip.addTarget(self, action: #selector(qualityChipTapped), for: .primaryActionTriggered)
        feedsChip.addTarget(self, action: #selector(feedsChipTapped), for: .primaryActionTriggered)
        tracksChip.addTarget(self, action: #selector(tracksChipTapped), for: .primaryActionTriggered)
        recordChip.style(title: "Record", icon: "record.circle", isPrimary: false)
        recordChip.addTarget(self, action: #selector(recordChipTapped), for: .primaryActionTriggered)
        feedsChip.isHidden = !isLive
        recordChip.isHidden = !(isLive && currentStream.hasArchive)
        chipsRow.axis = .horizontal
        chipsRow.spacing = 14
        chipsRow.addArrangedSubview(qualityChip)
        chipsRow.addArrangedSubview(feedsChip)
        chipsRow.addArrangedSubview(tracksChip)
        chipsRow.addArrangedSubview(recordChip)
        chipsRow.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(chipsRow)

        scrubberFocus.translatesAutoresizingMaskIntoConstraints = false
        surfOverlay.addSubview(scrubberFocus)

        for label in [startTimeLabel, endTimeLabel] {
            label.font = AppTheme.font(19, weight: .semibold)
            label.textColor = UIColor(white: 0.65, alpha: 1)
            label.translatesAutoresizingMaskIntoConstraints = false
            surfOverlay.addSubview(label)
        }

        NSLayoutConstraint.activate([
            knob.centerYAnchor.constraint(equalTo: progressTrack.centerYAnchor),
            knob.centerXAnchor.constraint(equalTo: progressFill.trailingAnchor),
            knob.widthAnchor.constraint(equalToConstant: 18),
            knob.heightAnchor.constraint(equalToConstant: 18),

            liveTick.centerYAnchor.constraint(equalTo: progressTrack.centerYAnchor),
            liveTick.widthAnchor.constraint(equalToConstant: 4),
            liveTick.heightAnchor.constraint(equalToConstant: 22),

            liveWord.centerXAnchor.constraint(equalTo: liveTick.centerXAnchor),
            liveWord.topAnchor.constraint(equalTo: progressTrack.bottomAnchor, constant: 10),

            liveFill.leadingAnchor.constraint(equalTo: progressFill.trailingAnchor),
            liveFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            liveFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),

            startTimeLabel.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            startTimeLabel.topAnchor.constraint(equalTo: progressTrack.bottomAnchor, constant: 10),
            endTimeLabel.trailingAnchor.constraint(equalTo: progressTrack.trailingAnchor),
            endTimeLabel.topAnchor.constraint(equalTo: progressTrack.bottomAnchor, constant: 10),

            behindLabel.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            behindLabel.bottomAnchor.constraint(equalTo: progressTrack.topAnchor, constant: -18),

            chipsRow.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            chipsRow.topAnchor.constraint(equalTo: progressTrack.bottomAnchor, constant: 26),

            scrubberFocus.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            scrubberFocus.trailingAnchor.constraint(equalTo: progressTrack.trailingAnchor),
            scrubberFocus.centerYAnchor.constraint(equalTo: progressTrack.centerYAnchor),
            scrubberFocus.heightAnchor.constraint(equalToConstant: 32)
        ])
        liveTickX = liveTick.centerXAnchor.constraint(equalTo: progressTrack.leadingAnchor)
        liveTickX?.isActive = true
        liveFillWidth = liveFill.widthAnchor.constraint(equalToConstant: 0)
        liveFillWidth?.isActive = true

        NSLayoutConstraint.activate([
            surfOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            surfOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            surfOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            surfOverlay.heightAnchor.constraint(equalToConstant: 340),

            infoStack.topAnchor.constraint(equalTo: surfOverlay.topAnchor, constant: 20),
            infoStack.leadingAnchor.constraint(equalTo: surfOverlay.leadingAnchor, constant: 60),

            surfScroll.topAnchor.constraint(equalTo: infoStack.bottomAnchor, constant: 16),
            surfScroll.leadingAnchor.constraint(equalTo: surfOverlay.leadingAnchor, constant: 60),
            surfScroll.trailingAnchor.constraint(equalTo: surfOverlay.trailingAnchor, constant: -60),
            surfScroll.bottomAnchor.constraint(equalTo: surfOverlay.bottomAnchor, constant: -20),

            surfStack.topAnchor.constraint(equalTo: surfScroll.topAnchor),
            surfStack.leadingAnchor.constraint(equalTo: surfScroll.leadingAnchor),
            surfStack.trailingAnchor.constraint(equalTo: surfScroll.trailingAnchor),
            surfStack.bottomAnchor.constraint(equalTo: surfScroll.bottomAnchor),
            surfStack.heightAnchor.constraint(equalTo: surfScroll.heightAnchor)
        ])

        buildSurfStrip()
    }

    private func buildSurfStrip() {
        surfStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !channels.isEmpty else { return }

        // Show channels around current index
        let range = max(0, currentChannelIndex - 5)...min(channels.count - 1, currentChannelIndex + 15)

        for i in range {
            let ch = channels[i]
            let card = SurfChannelCard(stream: ch, name: cleanName(ch), isCurrent: i == currentChannelIndex)
            card.setProgram(EPGStore.shared.current(forStream: ch.streamId))
            card.onSelect = { [weak self] in
                self?.switchToChannel(at: i)
            }
            surfStack.addArrangedSubview(card)
        }
    }

    private func switchToChannel(at index: Int) {
        guard index >= 0, index < channels.count, index != currentChannelIndex else { return }
        lastChannelIndex = currentChannelIndex
        currentChannelIndex = index
        // Surf zaps resolve to the best feed too — same rule as page tunes.
        wasAutoPicked = true
        autoAdvancesLeft = 2
        let stream = ChannelFeedPreference.resolve(channels[index],
                                                   catalog: XtreamAPI.shared.cachedCatalog())
        loadStream(stream)
        buildSurfStrip()
        onChannelChanged?(stream)
        scheduleSurfHide()
    }

    // MARK: - Gestures

    private func setupGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrubPan))
        pan.delegate = self
        view.addGestureRecognizer(pan)

        let swipeUp = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeUp))
        swipeUp.direction = .up
        view.addGestureRecognizer(swipeUp)

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeDown))
        swipeDown.direction = .down
        view.addGestureRecognizer(swipeDown)
    }

    /// Touch-surface scrubbing while the bar is up: a full swipe across
    /// the remote pans about half the live window.
    @objc private func handleScrubPan(_ gesture: UIPanGestureRecognizer) {
        guard isSurfVisible, !stripVisible, !isPanelVisible,
              let item = player?.currentItem,
              let range = item.seekableTimeRanges.last?.timeRangeValue,
              range.duration.seconds > 10 else { return }
        _ = range
        if gesture.state == .ended || gesture.state == .cancelled {
            // Lifting the finger LANDS the scrub.
            if abs(pendingScrub) > 1 { commitScrub() }
            return
        }
        if gesture.state == .began { panAccumulator = 0 }
        let translation = gesture.translation(in: view).x
        gesture.setTranslation(.zero, in: view)
        // Deadband: a thumb resting on the touch surface jitters a few
        // points — that must never move the playhead.
        panAccumulator += translation
        guard abs(panAccumulator) > 14 else { return }
        beginScrubIfNeeded()
        // Pixel-true: one point of swipe moves the knob one point on the
        // track, whatever time scale the track currently represents.
        pendingScrub += Double(translation) * scrubSecondsPerPoint()
        clampScrubToBounds()
        surfTimer?.invalidate()
        refreshControlBar()
    }

    private var panAccumulator: CGFloat = 0

    private static func hms(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Seconds of content represented by one on-screen point of the track —
    /// program duration when the track is the show, buffer duration when it
    /// is the rewind window.
    private func scrubSecondsPerPoint() -> Double {
        if !isLive, let d = player?.currentItem?.duration.seconds, d.isFinite, d > 0 {
            return d / Double(trackWidth)
        }
        let rateRef = player?.currentItem.map { Date().addingTimeInterval(-stableBehindLive(item: $0)) } ?? Date()
        if let program = currentEPGProgram() ?? Self.clockBlockProgram(at: rateRef),
           program.end > program.start {
            return program.end.timeIntervalSince(program.start) / Double(trackWidth)
        }
        if let range = player?.currentItem?.seekableTimeRanges.last?.timeRangeValue {
            return range.duration.seconds / Double(trackWidth)
        }
        return 0.1
    }

    /// When this player is on a catch-up (timeshift) stream, the wall-clock
    /// moment its position 0 corresponds to — lets the program bar keep
    /// telling the truth across live and catch-up playback.
    private var timeshiftAnchor: Date?
    private var liveJoinWall: Date?
    private var liveJoinPosition: Double = 0
    /// Our own integration of "seconds of content actually played" — the
    /// ONLY trustworthy playback clock on this provider. Stream timelines
    /// jump across discontinuities and the embedded program-date-time is
    /// garbage, so nothing display-related reads them.
    private var playedSeconds: Double = 0
    private var liveClockTimer: Timer?

    private func startLiveClock() {
        liveClockTimer?.invalidate()
        liveClockTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.player?.timeControlStatus == .playing {
                self.playedSeconds += 0.25
            }
        }
    }

    /// Seconds behind the live edge: wall time since join minus content
    /// played. Pauses and stalls grow it; playback holds it; seeks adjust
    /// it explicitly at commit. No stream-timeline inputs.
    private func stableBehindLive(item: AVPlayerItem) -> Double {
        if let anchor = timeshiftAnchor {
            let position = scrubBase ?? item.currentTime().seconds
            return max(0, Date().timeIntervalSince(anchor.addingTimeInterval(position)))
        }
        guard let joinWall = liveJoinWall else { return 0 }
        return max(0, Date().timeIntervalSince(joinWall) - playedSeconds)
    }

    /// The current half-hour block as an untitled program: broadcast TV
    /// aligns to :00/:30, so this is the honest no-guide approximation of
    /// "the show" — left edge 10:00, right edge 10:30.
    private static func clockBlockProgram(at reference: Date = Date()) -> LiveProgram? {
        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: reference)
        comps.minute = (comps.minute ?? 0) >= 30 ? 30 : 0
        comps.second = 0
        guard let start = cal.date(from: comps) else { return nil }
        return LiveProgram(title: "", desc: nil,
                           start: start, end: start.addingTimeInterval(1800))
    }

    /// Guide lookup chain: the playing stream may be a quality VARIANT
    /// whose id carries no guide data — fall back to the lineup channel
    /// this player was opened on, which is where the sweep keyed it.
    private func currentEPGProgram() -> LiveProgram? {
        if let cached = currentProgram, cached.end > Date() { return cached }
        if let p = EPGStore.shared.current(forStream: currentStream.streamId) { return p }
        if channels.indices.contains(currentChannelIndex) {
            return EPGStore.shared.current(forStream: channels[currentChannelIndex].streamId)
        }
        return nil
    }

    /// Scrub bounds. Live with guide data on an archive channel: the WHOLE
    /// program back to its start (commits beyond the buffer reconnect via
    /// catch-up). Otherwise: the seekable buffer.
    private func clampScrubToBounds() {
        guard let item = player?.currentItem,
              let range = item.seekableTimeRanges.last?.timeRangeValue else { return }
        let base = scrubBase ?? item.currentTime().seconds
        var minOffset = range.start.seconds - base
        var maxOffset = (range.start.seconds + range.duration.seconds - 2) - base
        if isLive {
            let now = Date()
            let watching = watchingWallClock(item: item, range: range)
            if let program = currentEPGProgram() ?? Self.clockBlockProgram(at: watching),
               currentStream.hasArchive {
                minOffset = program.start.timeIntervalSince(watching)
            }
            // Never scrub into the future.
            maxOffset = min(maxOffset, now.timeIntervalSince(watching) - 2)
        }
        pendingScrub = max(minOffset, min(maxOffset, pendingScrub))
    }

    /// Wall-clock time of the frame currently playing (or aimed at).
    private func watchingWallClock(item: AVPlayerItem, range: CMTimeRange) -> Date {
        Date().addingTimeInterval(-stableBehindLive(item: item))
    }

    private func clampScrub(to range: CMTimeRange) {
        clampScrubToBounds()
    }

    // MARK: - Arrow input (system-player feel)

    /// Tap = skip, with escalation on rapid presses (10s, 30s, 1m, 5m, 10m —
    /// hammering left across LOTR actually gets somewhere). Hold past 0.35s
    /// = continuous accelerating glide.
    private var scanTimer: Timer?
    private var holdTimer: Timer?
    private var scanDirection: Double = 0
    private var scanSpeed: Double = 0
    private var glideActive = false
    private var lastTapAt = Date.distantPast
    private var lastTapDirection: Double = 0
    private var tapStepIndex = 0
    private static let tapSteps: [Double] = [10, 30, 60, 300, 600]

    private func arrowPressed(direction: Double) {
        surfTimer?.invalidate()
        scanDirection = direction
        glideActive = false
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            // Only a HOLD freezes playback for preview; taps seek live.
            self?.beginScrubIfNeeded()
            self?.beginGlide()
        }
    }

    private func beginGlide() {
        glideActive = true
        scanSpeed = 20
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.isSurfVisible, self.scrubBase != nil else {
                self.scanTimer?.invalidate()
                self.scanTimer = nil
                self.glideActive = false
                return
            }
            self.pendingScrub += self.scanDirection * self.scanSpeed / 30.0
            self.scanSpeed = min(240, self.scanSpeed * 1.06)
            self.clampScrubToBounds()
            self.refreshControlBar()
        }
    }

    private func arrowReleased() {
        holdTimer?.invalidate()
        holdTimer = nil
        if glideActive {
            // Release LANDS the glide — no separate commit step.
            glideActive = false
            scanTimer?.invalidate()
            scanTimer = nil
            commitScrub()
            return
        }
        // Tap: an IMMEDIATE seek, playback keeps rolling. Rapid presses in
        // one direction escalate the step (10s, 30s, 1m, 5m, 10m).
        let now = Date()
        if now.timeIntervalSince(lastTapAt) < 1.2, lastTapDirection == scanDirection {
            tapStepIndex = min(tapStepIndex + 1, Self.tapSteps.count - 1)
        } else {
            tapStepIndex = 0
        }
        lastTapAt = now
        lastTapDirection = scanDirection
        pendingScrub += scanDirection * Self.tapSteps[tapStepIndex]
        clampScrubToBounds()
        commitScrub()
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .leftArrow || $0.type == .rightArrow }),
           holdTimer != nil || glideActive || scanTimer != nil {
            // Unconditional: if the bar hid between press and release, the
            // old guard skipped this and the glide timer ran FOREVER,
            // dragging the knob to the end of the bar in lockstep with the
            // sliding clamp.
            arrowReleased()
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        holdTimer?.invalidate()
        scanTimer?.invalidate()
        glideActive = false
        super.pressesCancelled(presses, with: event)
    }

    /// First scrub input pauses playback and captures the aim baseline —
    /// the knob must not drift forward under the user mid-aim.
    private func beginScrubIfNeeded() {
        guard scrubBase == nil else { return }
        scrubBase = player?.currentItem?.currentTime().seconds
        if player?.timeControlStatus != .paused { player?.pause() }
    }

    @objc private func handleSwipeUp() {
        guard isLive else {
            if !isSurfVisible { showSurf() }
            return
        }
        if !isSurfVisible {
            showSurf()
        } else if !stripVisible {
            return
        } else {
            // Channel up
            let newIndex = currentChannelIndex - 1
            if newIndex >= 0 {
                switchToChannel(at: newIndex)
            }
        }
    }

    @objc private func handleSwipeDown() {
        if isSurfVisible {
            hideSurf()
        } else if !isPanelVisible {
            showPanel()
        }
    }

    private func showSurf(withStrip: Bool = false) {
        // The channel strip is retired — the transport bar with its chip
        // row is the player's one overlay.
        isSurfVisible = true
        stripVisible = false
        focusAnchor.focusAllowed = false
        surfOverlay.isHidden = false
        surfScroll.isHidden = true
        for element in [progressTrack, liveWord, behindLabel,
                        startTimeLabel, endTimeLabel, clockLabel, stateBadge] {
            element.isHidden = false
        }
        chipsRow.isHidden = false
        scrubberFocus.isHidden = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        refreshControlBar()
        barTimer?.invalidate()
        barTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshControlBar()
        }
        UIView.animate(withDuration: 0.3) {
            self.surfOverlay.alpha = 1
        }
        scheduleSurfHide()
    }

    /// Clock, live/paused badge, and program progress for the control bar.
    private func refreshControlBar() {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        clockLabel.text = f.string(from: Date())

        let paused = player?.timeControlStatus == .paused
        if isLive, paused, let since = pausedAtWallClock.map({ Int(Date().timeIntervalSince($0)) }), since >= 1 {
            stateBadge.text = String(format: "  PAUSED · %d:%02d BEHIND  ", since / 60, since % 60)
        } else if paused {
            stateBadge.text = "  PAUSED  "
        } else {
            stateBadge.text = "  LIVE  "
        }
        stateBadge.backgroundColor = paused ? UIColor(white: 0.25, alpha: 1) : AppTheme.liveRed

        guard let item = player?.currentItem,
              let range = item.seekableTimeRanges.last?.timeRangeValue,
              range.duration.seconds > 10 else {
            progressTrack.isHidden = true
            knob.isHidden = true
            liveTick.isHidden = true
            behindLabel.text = nil
            startTimeLabel.text = nil
            endTimeLabel.text = nil
            return
        }
        let bufferStart = range.start.seconds
        let liveEdge = bufferStart + range.duration.seconds
        // Frozen baseline while aiming; live position otherwise.
        let rawCurrent = (scrubBase ?? item.currentTime().seconds) + pendingScrub
        let current = timeshiftAnchor == nil ? max(bufferStart, min(liveEdge, rawCurrent)) : rawCurrent
        // Display basis: stable wall-clock math, never the sliding window.
        let behindLive = isLive ? max(0, stableBehindLive(item: item) - pendingScrub) : max(0, liveEdge - current)

        progressTrack.isHidden = false
        // YouTube TV grammar: no persistent dot — the fill edge IS the
        // position. The knob appears while the scrubber is focused or a
        // scrub is being aimed.
        knob.isHidden = !(scrubBase != nil || abs(pendingScrub) > 1 || scrubberFocused)

        let timeFmt = XtreamAPI.epgDisplayFormatter
        if !isLive {
            // VOD: plain duration timeline — elapsed left, remaining right.
            let duration = item.duration.seconds
            guard duration.isFinite, duration > 0 else { return }
            let fraction = max(0, min(1, current / duration))
            progressWidth?.constant = trackWidth * fraction
            liveTick.isHidden = true
            liveWord.isHidden = true
            liveFillWidth?.constant = 0
            stateBadge.isHidden = player?.timeControlStatus != .paused
            startTimeLabel.text = nil
            endTimeLabel.text = "\(Self.hms(current)) / \(Self.hms(duration))"
            if abs(pendingScrub) > 1 {
                behindLabel.text = String(format: "SEEK %@%d:%02d",
                                          pendingScrub < 0 ? "-" : "+",
                                          Int(abs(pendingScrub)) / 60, Int(abs(pendingScrub)) % 60)
            } else {
                behindLabel.text = nil
            }
            if scrubBase != nil {
                UIView.animate(withDuration: 0.05, delay: 0, options: [.curveLinear, .allowUserInteraction]) {
                    self.surfOverlay.layoutIfNeeded()
                }
            }
            return
        }
        if let cached = currentProgram, cached.end <= Date() { currentProgram = nil }
        // No guide data? Synthesize the half-hour block AROUND WHAT IS
        // PLAYING — anchoring to "now" pinned the knob to an edge the
        // moment a pause crossed a block boundary.
        let watchingRef = Date().addingTimeInterval(-behindLive)
        let program = currentEPGProgram() ?? Self.clockBlockProgram(at: watchingRef)
        if let program, program.end > program.start {
            // Track = the SHOW. Red tick = where live is in it; knob = you.
            let duration = program.end.timeIntervalSince(program.start)
            let now = Date()
            let liveFrac = max(0, min(1, now.timeIntervalSince(program.start) / duration))
            let watching = now.addingTimeInterval(-behindLive)
            let knobFrac = max(0, min(1, watching.timeIntervalSince(program.start) / duration))
            progressWidth?.constant = trackWidth * knobFrac
            liveFillWidth?.constant = max(0, trackWidth * (liveFrac - knobFrac))
            liveTick.isHidden = true
            liveWord.isHidden = false
            liveTickX?.constant = trackWidth * liveFrac
            startTimeLabel.text = nil
            // YouTube TV readout: position into the show / show length.
            let intoShow = max(0, watching.timeIntervalSince(program.start))
            endTimeLabel.text = "\(Self.hms(intoShow)) / \(Self.hms(duration))"
        } else {
            // No guide data: a stable virtual window — LIVE pinned right,
            // the knob backed off by exactly how far behind you are. The
            // provider's seekable window is deliberately NOT an input here:
            // it slides and flips between discontinuity ranges.
            let window = max(behindLive + 60, 120)
            let fraction = max(0, min(1, 1 - behindLive / window))
            progressWidth?.constant = trackWidth * fraction
            liveFillWidth?.constant = max(0, trackWidth * (1 - fraction))
            liveTick.isHidden = true
            liveWord.isHidden = false
            liveTickX?.constant = trackWidth
            startTimeLabel.text = nil
            endTimeLabel.text = behindLive > 8
                ? String(format: "-%d:%02d", Int(behindLive) / 60, Int(behindLive) % 60)
                : nil
        }

        if scrubBase != nil {
            UIView.animate(withDuration: 0.05, delay: 0, options: [.curveLinear, .allowUserInteraction]) {
                self.surfOverlay.layoutIfNeeded()
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["PRIME_BAR_TRACE"] == "1" {
            let frac = Double(progressWidth?.constant ?? 0) / Double(trackWidth)
            Perf.mark(String(format: "bar frac=%.3f behind=%.1fs pending=%.1f", frac, behindLive, pendingScrub))
        }
        #endif
        if abs(pendingScrub) > 1 {
            behindLabel.text = String(format: "SEEK %@%d:%02d",
                                      pendingScrub < 0 ? "-" : "+",
                                      Int(abs(pendingScrub)) / 60, Int(abs(pendingScrub)) % 60)
        } else if behindLive > 8 {
            behindLabel.text = String(format: "%d:%02d BEHIND LIVE", Int(behindLive) / 60, Int(behindLive) % 60)
        } else {
            behindLabel.text = nil
        }
    }

    /// Commit a pending scrub. VOD and in-buffer live: a plain seek. Live
    /// beyond the buffer on an archive channel: reconnect via catch-up at
    /// the target wall-clock. Back near now: rejoin the live stream.
    private func commitScrub() {
        guard let item = player?.currentItem,
              let range = item.seekableTimeRanges.last?.timeRangeValue else {
            pendingScrub = 0
            scrubBase = nil
            return
        }
        let start = range.start.seconds
        let end = start + range.duration.seconds
        let base = scrubBase ?? item.currentTime().seconds
        let offset = pendingScrub
        pendingScrub = 0
        scrubBase = nil
        pausedAtWallClock = nil

        if isLive {
            let targetWall = watchingWallClockForCommit(base: base, range: range, offset: offset)
            let now = Date()
            // Rejoining the live edge: drop any catch-up stream.
            if targetWall > now.addingTimeInterval(-12), timeshiftAnchor != nil {
                timeshiftAnchor = nil
                loadStream(currentStream)
                scheduleSurfHide()
                return
            }
            let bufferStartWall = now.addingTimeInterval(-(end - start)) // approx: buffer trails now
            if timeshiftAnchor == nil, targetWall < bufferStartWall.addingTimeInterval(8),
               currentStream.hasArchive {
                // Beyond the buffer: catch-up from the target moment.
                startCatchUp(at: targetWall)
                return
            }
            if timeshiftAnchor != nil {
                // Within (or re-anchoring) catch-up: cheapest correct move is
                // a fresh catch-up stream at the new moment.
                startCatchUp(at: targetWall)
                return
            }
        }

        let target = max(start, min(end - 2, base + offset))
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                     toleranceBefore: .zero,
                     toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
        if isLive { playedSeconds += (target - base) }
        player?.play()
        refreshControlBar()
        scheduleSurfHide()
    }

    private func watchingWallClockForCommit(base: Double, range: CMTimeRange, offset: Double) -> Date {
        if let anchor = timeshiftAnchor {
            return anchor.addingTimeInterval(base + offset)
        }
        let liveEdge = range.start.seconds + range.duration.seconds
        return Date().addingTimeInterval(-(liveEdge - (base + offset)))
    }

    /// Tear into the provider's catch-up stream at a wall-clock moment.
    private func startCatchUp(at targetWall: Date) {
        let minutes = max(30, Int(Date().timeIntervalSince(targetWall) / 60) + 240)
        guard let url = XtreamAPI.shared.timeshiftURL(streamId: currentStream.streamId,
                                                      start: targetWall,
                                                      durationMinutes: minutes) else { return }
        Perf.mark("catch-up commit at \(targetWall)")
        timeshiftAnchor = targetWall
        let item = AVPlayerItem(url: url)
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            Task { @MainActor in
                if status == .readyToPlay { self?.player?.play() }
                if status != .unknown { self?.spinner.stopAnimating() }
            }
        }
        qualityMonitor.attach(to: item)
        player?.replaceCurrentItem(with: item)
        spinner.startAnimating()
        showPill("  PLAYING FROM \(XtreamAPI.epgDisplayFormatter.string(from: targetWall))  ")
        refreshControlBar()
        scheduleSurfHide()
    }

    private func hideSurf() {
        isSurfVisible = false
        wantChipsFocus = false
        focusAnchor.focusAllowed = true
        setNeedsFocusUpdate()
        barTimer?.invalidate()
        surfTimer?.invalidate()
        UIView.animate(withDuration: 0.3, animations: {
            self.surfOverlay.alpha = 0
        }) { _ in
            // Alpha-zero views still take focus on a plain VC; hide for real.
            if !self.isSurfVisible { self.surfOverlay.isHidden = true }
        }
    }

    private func scheduleSurfHide() {
        surfTimer?.invalidate()
        surfTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            guard let self else { return }
            // Never hide out from under a paused player, a half-made
            // scrub, or someone navigating the chip row.
            if self.player?.timeControlStatus == .paused || abs(self.pendingScrub) > 1 || self.chipsFocused {
                self.scheduleSurfHide()
                return
            }
            self.hideSurf()
        }
    }
}

// MARK: - Surf Channel Card



/// Plain video surface backed by AVPlayerLayer.
private final class LiveVideoView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}


extension LiveTVPlayerViewController: UIGestureRecognizerDelegate {
    /// The scrub pan must yield everything vertical to the swipe
    /// recognizers — it was swallowing swipe-down and locking the
    /// Quality/Feeds panel away.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.4
    }
}

/// Invisible, focusable. Holds the focus engine inside the player so remote
/// presses route through this controller instead of the page behind it.
/// Yields focusability while the control bar is up so the bar's elements
/// own the focus geometry.
private final class FocusAnchorView: UIView {
    var focusAllowed = true
    override var canBecomeFocused: Bool { focusAllowed }
}

/// The scrubber as a real focus target — sits over the track; left/right
/// scrub while it is focused, down reaches the chips, select commits or
/// toggles pause.
private final class ScrubberFocusView: UIView {
    override var canBecomeFocused: Bool { true }
}

/// Audio & Subtitles tab: the asset's media selection groups as buttons.
final class MediaTracksViewController: UIViewController {

    private weak var player: AVPlayer?
    private let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 80),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor)
        ])
    }

    func reload(player: AVPlayer?) {
        self.player = player
        guard isViewLoaded else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let item = player?.currentItem else { return }
        Task { [weak self] in
            guard let self else { return }
            let asset = item.asset
            var sections: [(String, AVMediaSelectionGroup, AVMediaCharacteristic)] = []
            if let audible = try? await asset.loadMediaSelectionGroup(for: .audible) {
                sections.append(("AUDIO", audible, .audible))
            }
            if let legible = try? await asset.loadMediaSelectionGroup(for: .legible) {
                sections.append(("SUBTITLES", legible, .legible))
            }
            await MainActor.run { self.build(sections: sections, item: item) }
        }
    }

    private func build(sections: [(String, AVMediaSelectionGroup, AVMediaCharacteristic)], item: AVPlayerItem) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !sections.isEmpty else {
            let empty = UILabel()
            empty.text = "No alternate audio or subtitle tracks in this stream."
            empty.font = AppTheme.font(22)
            empty.textColor = UIColor(white: 0.5, alpha: 1)
            stack.addArrangedSubview(empty)
            return
        }
        for (title, group, _) in sections {
            let header = UILabel()
            header.attributedText = NSAttributedString(string: title, attributes: [
                .font: AppTheme.font(17, weight: .bold),
                .foregroundColor: UIColor(white: 0.45, alpha: 1),
                .kern: 2.0
            ])
            stack.addArrangedSubview(header)

            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            if group.allowsEmptySelection {
                stack.addArrangedSubview(trackButton(
                    title: "Off", isOn: selected == nil) { [weak self] in
                        self?.player?.currentItem?.select(nil, in: group)
                        self?.reload(player: self?.player)
                    })
            }
            for option in group.options {
                let name = option.displayName
                stack.addArrangedSubview(trackButton(
                    title: name, isOn: option == selected) { [weak self] in
                        self?.player?.currentItem?.select(option, in: group)
                        self?.reload(player: self?.player)
                    })
            }
        }
    }

    private func trackButton(title: String, isOn: Bool, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: AppTheme.font(23, weight: .semibold),
            .foregroundColor: UIColor.white
        ])
        if isOn {
            text.append(NSAttributedString(string: "   SELECTED", attributes: [
                .font: AppTheme.font(14, weight: .bold),
                .foregroundColor: AppTheme.accent,
                .kern: 1.2
            ]))
        }
        let focusedText = NSMutableAttributedString(attributedString: text)
        focusedText.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: focusedText.length)) { value, range, _ in
            if let color = value as? UIColor, (color.cgColor.components?.first ?? 1) > 0.5 {
                focusedText.addAttribute(.foregroundColor, value: UIColor.black, range: range)
            }
        }
        config.attributedTitle = AttributedString(text)
        config.background.backgroundColor = UIColor(white: 0.09, alpha: 1)
        config.background.cornerRadius = 10
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        let button = UIButton(configuration: config)
        button.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            c.attributedTitle = AttributedString(btn.isFocused ? focusedText : text)
            c.background.backgroundColor = btn.isFocused ? .white : UIColor(white: 0.09, alpha: 1)
            btn.configuration = c
        }
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }
}
