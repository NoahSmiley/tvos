import UIKit

final class HomeViewController: UIViewController {

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    /// Cinematic auto-cycling hero at the top of Home — the first thing the
    /// user sees. Populated from Continue Watching / Latest content as it loads.
    private let heroBanner = HeroBannerView()
    private let heroPlaceholder = UIView()
    /// Same-frame scroll pin for the boot window: nothing is allowed to
    /// move the page off the masthead until the USER moves focus into the
    /// rows. Kills the launch down-then-up twitch at the physics level,
    /// whatever its trigger (focus races, row insertion, anything).
    private var bootScrollPin = true
    #if DEBUG
    private var vodTestFired = false
    #endif
    private var heroPlaceholderHeight: NSLayoutConstraint?
    /// De-dupes items fed into the hero and caps how many it cycles through.
    private var heroItems: [JellyfinItem] = []
    private var heroSeenIds = Set<String>()
    /// One seed per launch: the hero deck shuffles into a fresh order on
    /// every app open (it used to lead with the same item every time), but
    /// stays stable across the staggered row arrivals within a session.
    private let heroOrderSeed = UInt64.random(in: .min ... .max)

    private var continueWatchingRow: MediaRowView?
    private var latestMoviesRow: MediaRowView?
    private var latestShowsRow: MediaRowView?
    private var collectionsRow: MediaRowView?
    private var liveTVWrapper: UIView?

    private var skeletonRows: [UIView] = []

    /// Token for the .playbackStateChanged subscription so we can remove it on
    /// dealloc (Home VC is cached by RootViewController and persists, so a
    /// leaked observer would keep firing reload work for the lifetime of the app).
    private var playbackObserver: NSObjectProtocol?

    /// In-flight async work, cancelled on dealloc. Keyed so each task can
    /// remove its own handle on completion — completed tasks are never
    /// "cancelled", so pruning by isCancelled left the array growing for the
    /// lifetime of this cached page.
    private var tasks: [UUID: Task<Void, Never>] = [:]

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupScrollView()
        setupSkeletons()
        setupRows()
        loadContent()

        #if DEBUG
        if ProcessInfo.processInfo.environment["PRIME_BOOT_PLAY_VOD"] == "1" {
            fireVodTestWhenReady(attempts: 20)
        }
        #endif

        playbackObserver = NotificationCenter.default.addObserver(
            forName: .playbackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.reloadResumeRow() }
    }

    deinit {
        tasks.values.forEach { $0.cancel() }
        if let playbackObserver {
            NotificationCenter.default.removeObserver(playbackObserver)
        }
    }

    private func track(_ task: Task<Void, Never>) {
        let id = UUID()
        tasks[id] = task
        Task { [weak self] in
            _ = await task.value
            self?.tasks.removeValue(forKey: id)
        }
    }

    #if DEBUG
    private func fireVodTestWhenReady(attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.vodTestFired else { return }
            if let first = self.continueWatchingRow?.items.first {
                self.vodTestFired = true
                Perf.mark("TEST vod auto-play \(first.name)")
                self.resumePlayback(of: first)
            } else if attempts > 0 {
                self.fireVodTestWhenReady(attempts: attempts - 1)
            }
        }
    }
    #endif

    /// Refreshes the Continue Watching row only — used after returning from playback.
    private func reloadResumeRow() {
        track(Task { [weak self] in
            guard let self else { return }
            do {
                let resume = try await JellyfinAPI.shared.getResumeItems()
                guard !Task.isCancelled else { return }
                self.continueWatchingRow?.setItems(resume)
                self.continueWatchingRow?.isHidden = resume.isEmpty
                self.continueWatchingRow?.superview?.isHidden = resume.isEmpty
            } catch {
                Log.error(.home, "reloadResumeRow: \(error)")
            }
        })
    }

    private func setupScrollView() {
        scrollView.contentInsetAdjustmentBehavior = .never
        // Locked until the hero exists: during boot the focus engine would
        // land on the first row card and visibly drag the viewport down
        // before the masthead arrives. Unlocked on hero reveal (6s safety
        // valve for empty libraries).
        scrollView.isUserInteractionEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.scrollView.isUserInteractionEnabled = true
        }
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.delegate = self
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        contentStack.axis = .vertical
        contentStack.spacing = 56   // generous vertical rhythm between rows
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            // No top inset — the hero starts at the very top edge, full-bleed.
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -60),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Immersive hero: ~72% of screen height, now truly edge-to-edge under
        // the floating rail. The first row overlaps the hero's faded bottom
        // edge so the page reads as one continuous cinematic surface.
        guard view.bounds.height > 0 else { return }
        heroBanner.setHeight(view.bounds.height * 0.72)
        if heroPlaceholderHeight == nil {
            heroPlaceholderHeight = heroPlaceholder.heightAnchor.constraint(
                equalToConstant: view.bounds.height * 0.72)
            heroPlaceholderHeight?.isActive = true
        }
    }

    /// Entering Home always lands on the hero (when populated) instead of
    /// whichever card happens to win the geometric focus search.
    /// Focus returning to the hero always reveals the full masthead — the
    /// engine alone only scrolls enough to expose the focused element.
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // User steering into the rows releases the boot pin — from here the
        // scroll belongs to them.
        if bootScrollPin, let next = context.nextFocusedView,
           next.isDescendant(of: scrollView), !next.isDescendant(of: heroBanner) {
            bootScrollPin = false
        }
        if let next = context.nextFocusedView, next.isDescendant(of: heroBanner),
           scrollView.contentOffset.y > 0 {
            coordinator.addCoordinatedAnimations({
                self.scrollView.setContentOffset(.zero, animated: false)
            })
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        heroBanner.isHidden ? super.preferredFocusEnvironments : [heroBanner]
    }

    private func setupSkeletons() {
        let styles: [SkeletonRowView.SkeletonStyle] = [.poster, .poster, .thumbnail]
        for style in styles {
            let skeleton = SkeletonRowView(style: style)
            let wrapper = paddedWrapper(skeleton, inset: Layout.screenPadding)
            contentStack.addArrangedSubview(wrapper)
            skeletonRows.append(wrapper)
        }
    }

    private func removeSkeletons() {
        UIView.animate(withDuration: 0.3) {
            for skeleton in self.skeletonRows {
                skeleton.alpha = 0
            }
        } completion: { _ in
            for skeleton in self.skeletonRows {
                skeleton.removeFromSuperview()
            }
            self.skeletonRows.removeAll()
        }
    }

    private func setupRows() {
        // Hero banner first — full-bleed, above all rows. Hidden until populated.
        heroBanner.delegate = self
        heroBanner.isHidden = true
        heroBanner.translatesAutoresizingMaskIntoConstraints = false

        // The masthead's space exists from the first frame. Hiding the hero
        // until data lands made rows render at the top and then get shoved
        // down when the hero inserted above them — the "page loads at the
        // bottom then jumps" effect. A shimmer placeholder of the same
        // height swaps out in place instead.
        heroPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        let shimmer = ShimmerView()
        shimmer.translatesAutoresizingMaskIntoConstraints = false
        heroPlaceholder.addSubview(shimmer)
        NSLayoutConstraint.activate([
            shimmer.topAnchor.constraint(equalTo: heroPlaceholder.topAnchor),
            shimmer.leadingAnchor.constraint(equalTo: heroPlaceholder.leadingAnchor),
            shimmer.trailingAnchor.constraint(equalTo: heroPlaceholder.trailingAnchor),
            shimmer.bottomAnchor.constraint(equalTo: heroPlaceholder.bottomAnchor, constant: -140)
        ])
        contentStack.addArrangedSubview(heroPlaceholder)
        contentStack.setCustomSpacing(-140, after: heroPlaceholder)

        contentStack.addArrangedSubview(heroBanner)
        // Pull the first row up *into* the hero's faded bottom so there's no
        // hard banner edge — the content surface is continuous.
        contentStack.setCustomSpacing(-140, after: heroBanner)

        continueWatchingRow = MediaRowView(title: "Continue Watching", style: .thumbnail)
        continueWatchingRow?.delegate = self
        // The row's whole purpose is resuming — selection plays immediately
        // (the series page stays reachable from Latest Shows / Library).
        continueWatchingRow?.onSelect = { [weak self] item in
            self?.resumePlayback(of: item)
        }
        continueWatchingRow?.isHidden = true
        contentStack.addArrangedSubview(paddedWrapper(continueWatchingRow!))

        latestMoviesRow = MediaRowView(title: "Latest Movies")
        latestMoviesRow?.delegate = self
        latestMoviesRow?.isHidden = true
        contentStack.addArrangedSubview(paddedWrapper(latestMoviesRow!))

        latestShowsRow = MediaRowView(title: "Latest Shows")
        latestShowsRow?.delegate = self
        latestShowsRow?.isHidden = true
        contentStack.addArrangedSubview(paddedWrapper(latestShowsRow!))

        collectionsRow = MediaRowView(title: "Collections")
        collectionsRow?.delegate = self
        collectionsRow?.isHidden = true
        contentStack.addArrangedSubview(paddedWrapper(collectionsRow!))

        // Live TV placeholder — built dynamically after data loads
        let ltvWrapper = UIView()
        ltvWrapper.isHidden = true
        contentStack.addArrangedSubview(ltvWrapper)
        liveTVWrapper = ltvWrapper
    }

    /// Rows are full-bleed and manage their own internal margins, so the
    /// default inset is 0; skeletons (plain stacks) pass the screen padding.
    private func paddedWrapper(_ child: UIView, inset: CGFloat = 0) -> UIView {
        let wrapper = UIView()
        wrapper.addSubview(child)
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: wrapper.topAnchor),
            child.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -inset),
            child.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])
        return wrapper
    }

    private func loadContent() {
        track(Task { [weak self] in
            guard let self else { return }
            if !JellyfinAPI.shared.isAuthenticated {
                await JellyfinAPI.shared.autoLogin()
            }

            guard JellyfinAPI.shared.isAuthenticated else {
                self.removeSkeletons()
                self.showConnectionError()
                return
            }

            do {
                async let resumeItems = JellyfinAPI.shared.getResumeItems()
                async let libraries = JellyfinAPI.shared.getLibraries()

                let resume = try await resumeItems
                guard !Task.isCancelled else { return }
                self.removeSkeletons()
                self.setRow(self.continueWatchingRow, items: resume)
                self.populateHero(from: resume)

                let libs = try await libraries
                guard !Task.isCancelled else { return }

                let movieLib = libs.first { $0.collectionType == "movies" }
                let tvLib = libs.first { $0.collectionType == "tvshows" }

                if let movieLib {
                    let movies = try await JellyfinAPI.shared.getLatestItems(parentId: movieLib.id)
                    guard !Task.isCancelled else { return }
                    self.setRow(self.latestMoviesRow, items: movies)
                    self.populateHero(from: movies)
                }

                if let tvLib {
                    let shows = try await JellyfinAPI.shared.getLatestItems(parentId: tvLib.id)
                    guard !Task.isCancelled else { return }
                    self.setRow(self.latestShowsRow, items: shows)
                    self.populateHero(from: shows)
                }

                // Load collections (BoxSets)
                self.track(Task { [weak self] in
                    guard let self else { return }
                    do {
                        // Try fetching BoxSet items directly
                        var response = try await JellyfinAPI.shared.getItems(
                            includeItemTypes: "BoxSet",
                            sortBy: "SortName",
                            sortOrder: "Ascending",
                            limit: 20
                        )

                        // Fallback: check for a dedicated "boxsets" library
                        if response.items.isEmpty, let boxsetLib = libs.first(where: { $0.collectionType == "boxsets" }) {
                            response = try await JellyfinAPI.shared.getItems(
                                parentId: boxsetLib.id,
                                sortBy: "SortName",
                                sortOrder: "Ascending",
                                limit: 20
                            )
                        }
                        guard !Task.isCancelled else { return }
                        self.setRow(self.collectionsRow, items: response.items)
                    } catch {
                        Log.error(.home, "Collections error: \(error)")
                    }
                })

                // Load recently watched Live TV
                self.track(Task { [weak self] in await self?.buildLiveTVSection() })

            } catch {
                self.removeSkeletons()
                self.showConnectionError(error)
            }
        })
    }

    /// Sets a row's items and hides it (and its padded wrapper) when empty.
    /// Newly-revealed rows rise-and-fade in for a staggered, considered entrance.
    private func setRow(_ row: MediaRowView?, items: [JellyfinItem]) {
        guard let row else { return }
        let wasHidden = row.superview?.isHidden ?? true
        row.setItems(items)
        row.isHidden = items.isEmpty
        row.superview?.isHidden = items.isEmpty

        if wasHidden && !items.isEmpty, let wrapper = row.superview {
            wrapper.alpha = 0
            wrapper.transform = CGAffineTransform(translationX: 0, y: 36)
            // Small per-row delay creates the cascade as rows arrive; the
            // spring gives each shelf a settled landing instead of a slide.
            let delay = Double(revealedRowCount) * 0.07
            revealedRowCount += 1
            Motion.settle({
                wrapper.alpha = 1
                wrapper.transform = .identity
            }, delay: delay)
        }
    }

    private var revealedRowCount = 0

    // MARK: - Playback

    /// Resumes a Continue Watching item from its saved position.
    private func resumePlayback(of item: JellyfinItem) {
        Task { [weak self] in
            guard let self else { return }
            await self.resumePlaybackResolved(of: item)
        }
    }

    private func resumePlaybackResolved(of item: JellyfinItem) async {
        guard let url = await JellyfinAPI.shared.playbackURL(itemId: item.id) else { return }
        let title: String
        if item.type == "Episode", let s = item.parentIndexNumber, let e = item.indexNumber {
            title = "S\(s)E\(e) - \(item.name)"
        } else {
            title = item.seriesName ?? item.name
        }
        let playerVC = LiveTVPlayerViewController(vod: .init(
            url: url, itemId: item.id, title: title,
            startPositionTicks: item.userData?.playbackPositionTicks ?? 0,
            item: item, nextEpisode: nil, onPlayNext: nil))
        present(playerVC, animated: true)
    }

    // MARK: - Hero

    /// Feeds fresh items into the hero, preferring those with backdrop art and
    /// avoiding duplicates. Caps at 8 so the auto-cycle stays snappy.
    private func populateHero(from items: [JellyfinItem]) {
        let additions = items.filter { heroSeenIds.insert($0.id).inserted }
        guard !additions.isEmpty else { return }
        heroItems.append(contentsOf: additions)
        heroItems = Array(heroItems.prefix(8))
        let firstReveal = heroBanner.isHidden
        heroBanner.isHidden = false
        var rng = SeededRandom(seed: heroOrderSeed)
        heroBanner.setItems(heroItems.shuffled(using: &rng))
        if firstReveal {
            // Boot race: rows that landed first pulled focus (and the
            // scroll) down-page before the hero existed. Reclaim the
            // masthead: unlock the content, reset the offset, hand focus to
            // the hero, and pin the top once more after any in-flight focus
            // scroll settles — unless the user has already moved into rows.
            scrollView.isUserInteractionEnabled = true
            heroPlaceholder.isHidden = true
            scrollView.setContentOffset(.zero, animated: false)
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self, self.scrollView.contentOffset.y > 0 else { return }
                let focused = UIScreen.main.focusedView
                let userIsInRows = focused.map {
                    $0.isDescendant(of: self.scrollView) && !$0.isDescendant(of: self.heroBanner)
                } ?? false
                if !userIsInRows {
                    self.scrollView.setContentOffset(.zero, animated: false)
                }
            }
        }
        // The page is focusable now — end the boot state (focus moves off
        // the collapsed rail onto the hero).
        (parent as? RootViewController)?.contentDidBecomeFocusable()
    }

    // MARK: - Error State

    /// Replaces the bare gray label with a designed, actionable error state:
    /// icon + message + a focusable Retry button. No more dead-end screens.
    private func showConnectionError(_ error: Error? = nil) {
        // Avoid stacking multiple error cards on repeated failures.
        contentStack.arrangedSubviews
            .filter { $0.tag == Self.errorCardTag }
            .forEach { $0.removeFromSuperview() }

        let card = EmptyStateView(
            icon: "wifi.exclamationmark",
            title: "Can't reach your server",
            message: error?.localizedDescription ?? "Check that Jellyfin is online and reachable, then try again.",
            actionTitle: "Retry"
        ) { [weak self] in
            self?.retryLoad()
        }
        card.tag = Self.errorCardTag
        card.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private static let errorCardTag = 8801

    private func retryLoad() {
        contentStack.arrangedSubviews
            .filter { $0.tag == Self.errorCardTag }
            .forEach { $0.removeFromSuperview() }
        setupSkeletons()
        loadContent()
    }
}

// MARK: - Hero Delegate

extension HomeViewController: HeroBannerDelegate {
    /// Hero "Play": movies and episodes play immediately at their resume
    /// position; series resolve their next-up episode first (falling back to
    /// S01E01), matching the detail page's Play behavior.
    func heroBannerDidRequestPlay(_ item: JellyfinItem) {
        if item.type == "Series" {
            track(Task { [weak self] in
                guard let self else { return }
                do {
                    var chosen = try await JellyfinAPI.shared.getNextUp(seriesId: item.id)
                    if chosen == nil {
                        chosen = try await JellyfinAPI.shared.getFirstEpisode(seriesId: item.id)
                    }
                    guard let episode = chosen, !Task.isCancelled else { return }
                    let fresh = (try? await JellyfinAPI.shared.getItem(id: episode.id)) ?? episode
                    self.resumePlayback(of: fresh)
                } catch {
                    Log.error(.home, "hero play: \(error)")
                }
            })
        } else {
            resumePlayback(of: item)
        }
    }

    func heroBannerDidSelectItem(_ item: JellyfinItem) {
        mediaRowDidSelectItem(item)
    }
}

// MARK: - Parallax

extension HomeViewController: UIScrollViewDelegate {
    /// Hands the scroll offset to the hero, which choreographs its own exit
    /// (text leaves fast, backdrop lags and dims) so rows never slide over
    /// legible hero text.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if bootScrollPin, scrollView.contentOffset.y != 0 {
            scrollView.contentOffset.y = 0
            return
        }
        heroBanner.applyScrollEffect(offset: scrollView.contentOffset.y)
    }
}

extension HomeViewController: MediaRowDelegate {
    func mediaRowDidSelectItem(_ item: JellyfinItem) {
        guard let rootVC = parent as? RootViewController else { return }

        // For episodes (continue watching), load the series detail page
        if item.type == "Episode", let seriesId = item.seriesId {
            track(Task { [weak rootVC] in
                guard let rootVC else { return }
                do {
                    let series = try await JellyfinAPI.shared.getItem(id: seriesId)
                    rootVC.showDetail(DetailViewController(item: series))
                } catch {
                    rootVC.showDetail(DetailViewController(item: item))
                }
            })
        } else if item.type == "BoxSet" {
            rootVC.showDetail(CollectionViewController(item: item))
        } else {
            rootVC.showDetail(DetailViewController(item: item))
        }
    }
}

// MARK: - Live TV Section (Recently Watched)

extension HomeViewController {
    /// Renders recently watched channels from persisted snapshots — name,
    /// id, and icon were saved at play time, so this never downloads the
    /// provider's full stream list (which could be thousands of entries
    /// fetched on every Home load just to resolve ten ids).
    func buildLiveTVSection() async {
        let recentStreams = RecentChannels.load()
        guard !recentStreams.isEmpty else { return }

        guard let wrapper = liveTVWrapper else { return }
        wrapper.subviews.forEach { $0.removeFromSuperview() }

        let label = UILabel()
        label.attributedText = AppTheme.sectionHeader("Live TV")
        label.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.clipsToBounds = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(scroll)

        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 24
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)

        for stream in recentStreams.prefix(10) {
            let cleanName = ChannelNames.clean(stream.name)
            let card = LiveTVCard(stream: stream, cleanName: cleanName)
            card.onSelect = { [weak self] in
                self?.playLiveTVStream(stream, cleanName: cleanName)
            }
            row.addArrangedSubview(card)
        }

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Layout.screenPadding),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 22),
            scroll.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Layout.screenPadding),
            scroll.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 260),
            row.topAnchor.constraint(equalTo: scroll.topAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.heightAnchor)
        ])

        wrapper.addRowFocusGuide(over: scroll, preferring: [scroll])
        wrapper.isHidden = false

        // Light hydration (per-stream now/next) — the full xmltv dump only
        // downloads when the Live TV page wants it.
        await EPGStore.shared.hydrate(streams: Array(recentStreams.prefix(10)))
        var epg: [Int: LiveProgram] = [:]
        for stream in recentStreams.prefix(10) {
            if let program = EPGStore.shared.current(forStream: stream.streamId) {
                epg[stream.streamId] = program
            }
        }
        if !epg.isEmpty {
            liveTVWrapper?.updateLiveTVCards(epg: epg)
        }
    }

    private func playLiveTVStream(_ stream: XtreamStream, cleanName: String) {
        guard let url = XtreamAPI.shared.streamURL(for: stream.streamId) else { return }
        RecentChannels.record(stream)
        let playerVC = PlayerViewController(streamURL: url, itemId: nil, title: cleanName, startPositionTicks: 0)
        present(playerVC, animated: true)
    }
}

/// Deterministic RNG (SplitMix64): random hero order per launch, stable
/// within one session as rows arrive.
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
