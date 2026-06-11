import UIKit
import AVKit

/// Live TV player with channel surf overlay.
/// Swipe up/down to browse channels, select to switch.
final class LiveTVPlayerViewController: AVPlayerViewController {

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

    init(stream: XtreamStream, channels: [XtreamStream], cleanName: @escaping (XtreamStream) -> String) {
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
        setupSurfOverlay()
        setupQualityPanels()
        loadStream(currentStream)
        setupGestures()

        // Play/pause never reaches pressesBegan on an AVPlayerViewController
        // (the system consumes it first) — a press-type gesture recognizer
        // is the reliable route on tvOS.
        let pp = UITapGestureRecognizer(target: self, action: #selector(playPausePressed))
        pp.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        view.addGestureRecognizer(pp)

        #if DEBUG
        if ProcessInfo.processInfo.environment["PRIME_TEST_PAUSE"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                Perf.mark("TEST pause fire"); self?.playPausePressed()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 16) { [weak self] in
                Perf.mark("TEST resume fire"); self?.playPausePressed()
            }
        }
        #endif
    }

    /// Wall-clock when the user paused; drives catch-up resume.
    private var pausedAtWallClock: Date?

    @objc func playPausePressed() {
        guard let player else { return }
        if player.timeControlStatus != .paused {
            pausedAtWallClock = Date()
            player.pause()
            Perf.mark("live PAUSED")
            showPill("  ⏸ PAUSED  ", autoHide: false)
            return
        }
        let gap = pausedAtWallClock.map { Date().timeIntervalSince($0) } ?? 0
        // Short pause: resume inside AVPlayer's buffered live window.
        // Long pause on an archived channel: reconnect via the provider's
        // catch-up stream from the paused moment — real unlimited pause.
        if gap > 25, currentStream.hasArchive, let pausedAt = pausedAtWallClock,
           let url = XtreamAPI.shared.timeshiftURL(
               streamId: currentStream.streamId,
               start: pausedAt.addingTimeInterval(-5),
               durationMinutes: 240) {
            Perf.mark("live RESUME via catch-up, gap=\(Int(gap))s")
            showPill("  ▶ CATCHING UP FROM WHERE YOU PAUSED  ")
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
            showPill("  ▶  ")
            player.play()
        }
        pausedAtWallClock = nil
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        surfTimer?.invalidate()
        epgTask?.cancel()
        statusObserver?.invalidate()
        qualityMonitor.detach()
        pillTimer?.invalidate()
        player?.pause()
    }

    /// Consume the Menu press so it dismisses the player instead of bubbling
    /// up to RootViewController and changing tabs underneath us. Play/Pause
    /// passes through to AVPlayerViewController so live TV pauses natively —
    /// AVPlayer buffers the HLS window, so pause/resume works for as long as
    /// the provider's live window allows.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            dismiss(animated: true)
            return
        }
        super.pressesBegan(presses, with: event)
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
            if item.status == .readyToPlay {
                Task { @MainActor in self?.player?.play() }
            }
        }

        // Set title metadata
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = cleanName(stream) as NSString
        playerItem.externalMetadata = [titleItem]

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

        // Update channel info on overlay
        channelInfoLabel.text = cleanName(stream)
        nowPlayingInfoLabel.text = "Loading..."

        epgTask?.cancel()
        if let program = EPGStore.shared.current(forStream: stream.streamId) {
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
        var text = program.title
        if let mins = program.minutesRemaining {
            text += " · \(mins)m left"
        }
        nowPlayingInfoLabel.text = text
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
        customInfoViewControllers = [quality, feeds]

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
        let host: UIView = contentOverlayView ?? view
        host.addSubview(verifyPill)
        NSLayoutConstraint.activate([
            verifyPill.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 24),
            verifyPill.trailingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.trailingAnchor, constant: -40),
            verifyPill.heightAnchor.constraint(equalToConstant: 52)
        ])
    }

    /// First confirmed measurement per tune: write the decoder's truth to
    /// the ledger, then either flash the verified numbers or — when an
    /// auto-picked feed proves worse than its label and a better-ranked
    /// feed exists — demote it and advance automatically.
    private func handleMeasurement(_ measured: MeasuredQuality) {
        guard measured.hasVideo, let cls = measured.resolutionClass else { return }
        VerifiedQualityStore.record(streamId: currentStream.streamId, measured)
        guard pillVerifiedStreamId != currentStream.streamId else { return }
        pillVerifiedStreamId = currentStream.streamId
        refreshFeedsPanel()

        let claimedRank = Double(ChannelFeeds.qualityTag(for: currentStream.name).1)
        if wasAutoPicked, autoAdvancesLeft > 0, measured.feedRank > claimedRank + 0.1 {
            let feeds = ChannelFeeds.variants(of: currentStream,
                                              in: XtreamAPI.shared.cachedCatalog())
            if let better = feeds.first(where: {
                $0.stream.streamId != currentStream.streamId &&
                ($0.effectiveRank < measured.feedRank ||
                 (!$0.isVerified && $0.effectiveRank <= measured.feedRank))
            }) {
                autoAdvancesLeft -= 1
                showPill("  ● Labeled \(ChannelFeeds.qualityTag(for: currentStream.name).0), measured \(cls) — switching to \(better.displayLabel)  ")
                loadStream(better.stream)
                return
            }
        }

        var text = "  ● \(cls)"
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

    private func setupSurfOverlay() {
        surfOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        surfOverlay.alpha = 0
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

        NSLayoutConstraint.activate([
            surfOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            surfOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            surfOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            surfOverlay.heightAnchor.constraint(equalToConstant: 220),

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
        let swipeUp = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeUp))
        swipeUp.direction = .up
        view.addGestureRecognizer(swipeUp)

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeDown))
        swipeDown.direction = .down
        view.addGestureRecognizer(swipeDown)
    }

    @objc private func handleSwipeUp() {
        if !isSurfVisible {
            showSurf()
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
        }
    }

    private func showSurf() {
        isSurfVisible = true
        buildSurfStrip()
        UIView.animate(withDuration: 0.3) {
            self.surfOverlay.alpha = 1
        }
        scheduleSurfHide()
    }

    private func hideSurf() {
        isSurfVisible = false
        surfTimer?.invalidate()
        UIView.animate(withDuration: 0.3) {
            self.surfOverlay.alpha = 0
        }
    }

    private func scheduleSurfHide() {
        surfTimer?.invalidate()
        surfTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            self?.hideSurf()
        }
    }
}

// MARK: - Surf Channel Card

