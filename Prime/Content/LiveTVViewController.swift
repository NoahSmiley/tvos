import UIKit

final class LiveTVViewController: UIViewController {

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private var sectionViews: [UIView] = []

    // Mapped categories: display name -> category IDs
    private static let sectionOrder: [(name: String, keywords: [String])] = [
        ("Entertainment", ["ENTERTAINMENT"]),
        ("Sports", ["SPORTS"]),
        ("News", ["NEWS"]),
        ("Kids", ["KIDS"]),
        ("Movies", ["MOVIES"]),
        ("Music", ["MUSIC"]),
        ("Lifestyle", ["SPECTRUM", "PEACOCK", "PRIME", "DIREC"]),
        ("4K Ultra HD", ["4K"]),
    ]

    private var categorySections: [(name: String, streams: [XtreamStream])] = []
    private var allStreamsCache: [Int: XtreamStream] = [:]
    /// Pre-resolved logos for channels whose own icon is the provider's
    /// generic placeholder — computed once per data load, off the main thread.
    private var fallbackIcons: [Int: URL] = [:]
    private var skeletonView: UIView?
    private var searchQuery = ""

    /// streamId -> current program. Filled from EPGStore (one xmltv fetch);
    /// survives rebuilds so program titles never vanish.
    private var epgCache: [Int: LiveProgram] = [:]
    private var epgLoadTask: Task<Void, Never>?

    /// The channel shelves. Cell reuse inside each row keeps only visible
    /// cards alive; rows themselves persist across search/recents updates.
    private var favoritesRow: LiveTVRowView?
    private var recentsRow: LiveTVRowView?
    private var sectionRows: [LiveTVRowView] = []
    private var eventsRow: LiveTVRowView?
    private var recordingsRow: LiveTVRowView?
    private var shownRecordings: [DVRRecording] = []
    private var dvrObserver: NSObjectProtocol?
    #if DEBUG
    private var bootPlayFired = false
    private var dvrTestFired = false
    #endif
    /// Dedicated game/PPV feeds currently carrying an event — the finals
    /// and playoff broadcasts the channel lineup can't see.
    private var eventStreams: [XtreamStream] = []
    private var favoritesObserver: NSObjectProtocol?

    /// "On Now" billboard reflecting the focused channel — editorial text
    /// instantly, muted live preview after focus settles.
    private let hero = LiveTVHeroView()

    /// Set when playback changes the recently-watched order; on return only
    /// the recents row's data refreshes — never the whole page.
    private var needsRecentsRefresh = false

    private var recentChannelIds: [Int] {
        UserDefaults.standard.array(forKey: PrimeKeys.recentChannels) as? [Int] ?? []
    }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        epgLoadTask?.cancel()
        if let stillObserver {
            NotificationCenter.default.removeObserver(stillObserver)
        }
        if let favoritesObserver {
            NotificationCenter.default.removeObserver(favoritesObserver)
        }
        if let epgObserver {
            NotificationCenter.default.removeObserver(epgObserver)
        }
    }

    private var stillObserver: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupLayout()
        // Instant open: last session's catalog renders immediately while the
        // network refresh runs behind it — the ~10s blank wait was the
        // provider's channel-list latency paid on every single visit.
        setupEntryFocusGuide()
        if hydrateFromCatalogCache() {
            loadAllData()
        } else {
            showSkeleton()
            loadAllData()
        }

        stillObserver = NotificationCenter.default.addObserver(
            forName: .channelStillCaptured, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let id = note.userInfo?["streamId"] as? Int else { return }
            self.favoritesRow?.refreshStill(for: id)
            self.recentsRow?.refreshStill(for: id)
            self.sectionRows.forEach { $0.refreshStill(for: id) }
        }

        favoritesObserver = NotificationCenter.default.addObserver(
            forName: .liveFavoritesChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshFavoritesRow() }

        epgObserver = NotificationCenter.default.addObserver(
            forName: .epgRefreshed, object: nil, queue: .main
        ) { [weak self] _ in self?.applyGuideToPage() }

        dvrObserver = NotificationCenter.default.addObserver(
            forName: .dvrChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshRecordingsRow() }
    }

    private var epgObserver: NSObjectProtocol?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if needsRecentsRefresh, !categorySections.isEmpty {
            needsRecentsRefresh = false
            refreshRecentsRow()
        }
    }

    /// Entering from the rail is a GEOMETRIC focus move that ignores
    /// preferred environments and lands on the toolbar. This guide lines
    /// the left edge, catches the entry, redirects it to the hero, then
    /// disarms so it never interferes with leaving toward the rail. It
    /// re-arms whenever focus departs the page.
    private let entryFocusGuide = UIFocusGuide()

    private func setupEntryFocusGuide() {
        view.addLayoutGuide(entryFocusGuide)
        NSLayoutConstraint.activate([
            entryFocusGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            entryFocusGuide.topAnchor.constraint(equalTo: view.topAnchor),
            entryFocusGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            entryFocusGuide.widthAnchor.constraint(equalToConstant: 8)
        ])
        entryFocusGuide.preferredFocusEnvironments = [hero]
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hero.setOnscreen(false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hero.setOnscreen(true)
        updateHeroVisibility()
    }

    /// Focusing anything in the billboard means "take me to the top" — the
    /// scroll engine on its own only reveals the focused button, leaving the
    /// logo, title, and page header cropped above the viewport.
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let next = context.nextFocusedView {
            if next.isDescendant(of: hero) {
                entryFocusGuide.isEnabled = false
            } else if !next.isDescendant(of: view) {
                entryFocusGuide.isEnabled = true
            }
        }
        if let next = context.nextFocusedView, next.isDescendant(of: hero) {
            coordinator.addCoordinatedAnimations({
                self.scrollView.setContentOffset(.zero, animated: false)
            }, completion: nil)
        }
    }

    /// Landing on Live TV puts the cursor on the billboard's Watch button —
    /// the hero is the page's center of gravity; shelves are the fallback.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if !hero.isHidden { return [hero] }
        if let row = firstPopulatedRow() { return [row] }
        return super.preferredFocusEnvironments
    }

    private func firstPopulatedRow() -> LiveTVRowView? {
        if let recentsRow, !recentsRow.isHidden { return recentsRow }
        return sectionRows.first { !$0.isHidden }
    }

    // MARK: - Layout

    private func setupLayout() {
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsVerticalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 56
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 68),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -60),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor)
        ])

        // Header
        let headerRow = UIView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        let titleLabel = UILabel()
        titleLabel.text = "Live TV"
        titleLabel.font = AppTheme.font(54, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleLabel)

        var searchConfig = UIButton.Configuration.plain()
        searchConfig.title = "  Search channels"
        searchConfig.image = UIImage(systemName: "magnifyingglass",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        searchConfig.baseForegroundColor = UIColor(white: 0.5, alpha: 1)
        searchConfig.background.backgroundColor = UIColor(white: 0.08, alpha: 1)
        searchConfig.background.cornerRadius = 16
        searchConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)
        searchConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(22, weight: .medium)
            return attr
        }
        let searchButton = UIButton(configuration: searchConfig)
        searchButton.contentHorizontalAlignment = .left
        searchButton.translatesAutoresizingMaskIntoConstraints = false
        searchButton.addTarget(self, action: #selector(searchTapped), for: .primaryActionTriggered)
        headerRow.addSubview(searchButton)

        var dvrConfig = UIButton.Configuration.plain()
        dvrConfig.title = "  DVR"
        dvrConfig.image = UIImage(systemName: "record.circle",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        dvrConfig.baseForegroundColor = UIColor(white: 0.5, alpha: 1)
        dvrConfig.background.backgroundColor = UIColor(white: 0.08, alpha: 1)
        dvrConfig.background.cornerRadius = 16
        dvrConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)
        dvrConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(22, weight: .medium)
            return attr
        }
        let dvrButton = UIButton(configuration: dvrConfig)
        dvrButton.addTarget(self, action: #selector(dvrTapped), for: .primaryActionTriggered)
        dvrButton.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(dvrButton)

        var guideConfig = UIButton.Configuration.plain()
        guideConfig.title = "  Guide"
        guideConfig.image = UIImage(systemName: "rectangle.grid.3x2",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        guideConfig.baseForegroundColor = UIColor(white: 0.5, alpha: 1)
        guideConfig.background.backgroundColor = UIColor(white: 0.08, alpha: 1)
        guideConfig.background.cornerRadius = 16
        guideConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)
        guideConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(22, weight: .medium)
            return attr
        }
        let guideButton = UIButton(configuration: guideConfig)
        guideButton.addTarget(self, action: #selector(guideTapped), for: .primaryActionTriggered)
        guideButton.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(guideButton)

        NSLayoutConstraint.activate([
            headerRow.heightAnchor.constraint(equalToConstant: 56),
            titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: Layout.screenPadding),
            titleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            searchButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -Layout.trailingPadding),
            searchButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            searchButton.widthAnchor.constraint(equalToConstant: 320),
            searchButton.heightAnchor.constraint(equalToConstant: 50),
            guideButton.trailingAnchor.constraint(equalTo: searchButton.leadingAnchor, constant: -16),
            guideButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            guideButton.heightAnchor.constraint(equalToConstant: 50),
            dvrButton.trailingAnchor.constraint(equalTo: guideButton.leadingAnchor, constant: -16),
            dvrButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            dvrButton.heightAnchor.constraint(equalToConstant: 50)
        ])
        // Pressing up from the billboard's Watch button (far left) must reach
        // these pills (far right) — outside the focus engine's cone. The
        // band guide catches any upward search and routes it here.
        headerRow.addRowFocusGuide(over: headerRow, preferring: [guideButton])
        contentStack.addArrangedSubview(headerRow)

        hero.isHidden = true
        hero.onWatch = { [weak self] streamId in
            guard let self, let stream = self.resolveStream(streamId) else { return }
            self.playStream(stream)
        }
        hero.onStartOver = { [weak self] streamId, program in
            guard let self, let stream = self.resolveStream(streamId) else { return }
            self.playTimeshift(stream, program: program)
        }
        contentStack.addArrangedSubview(hero)
        contentStack.setCustomSpacing(40, after: headerRow)
        contentStack.setCustomSpacing(48, after: hero)
        scrollView.delegate = self
    }

    // MARK: - Skeleton

    private func showSkeleton() {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let heroBlock = ShimmerView()
        heroBlock.layer.cornerRadius = 0
        heroBlock.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(heroBlock)

        let title = ShimmerView.textSkeleton(width: 200, height: 28)
        title.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(title)

        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 36
        row.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(row)

        for _ in 0..<5 {
            let card = ShimmerView()
            card.layer.cornerRadius = 14
            card.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                card.widthAnchor.constraint(equalToConstant: 300),
                card.heightAnchor.constraint(equalToConstant: 220)
            ])
            row.addArrangedSubview(card)
        }

        NSLayoutConstraint.activate([
            heroBlock.topAnchor.constraint(equalTo: wrapper.topAnchor),
            heroBlock.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            heroBlock.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            heroBlock.heightAnchor.constraint(equalToConstant: 340),
            title.topAnchor.constraint(equalTo: heroBlock.bottomAnchor, constant: 48),
            title.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Layout.screenPadding),
            row.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 16),
            row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Layout.screenPadding),
            row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])
        contentStack.addArrangedSubview(wrapper)
        skeletonView = wrapper
    }

    private func removeSkeleton() {
        guard let sv = skeletonView else { return }
        UIView.animate(withDuration: 0.3) { sv.alpha = 0 } completion: { _ in sv.removeFromSuperview() }
        skeletonView = nil
    }

    // MARK: - Data Loading

    private var renderedFromCache = false

    private struct CatalogCache: Codable {
        struct Section: Codable {
            let name: String
            let streams: [XtreamStream]
        }
        let sections: [Section]
        let savedAt: Date
    }

    private static var catalogCacheURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                                 in: .userDomainMask).first else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("livetv-catalog-v3.json")
    }

    /// Renders last session's channel shelves instantly. Returns true when
    /// the page is already on screen from cache.
    private func hydrateFromCatalogCache() -> Bool {
        // File first; UserDefaults mirror second (tvOS purges Application
        // Support and reinstalls reset it — the mirror survives both).
        var payload = Self.catalogCacheURL.flatMap { try? Data(contentsOf: $0) }
        if payload == nil {
            payload = UserDefaults.standard.data(forKey: "livetv.catalogMirror")
            if payload != nil { Perf.mark("catalog from defaults mirror") }
        }
        guard let data = payload,
              let cache = try? JSONDecoder().decode(CatalogCache.self, from: data),
              Date().timeIntervalSince(cache.savedAt) < 7 * 24 * 3600,
              !cache.sections.isEmpty else { return false }

        categorySections = cache.sections.map { ($0.name, $0.streams) }
        for section in categorySections {
            for s in section.streams { allStreamsCache[s.streamId] = s }
        }
        renderedFromCache = true
        Perf.mark("hydrated from disk cache")

        Task { [weak self] in
            guard let self else { return }
            // Fallback icons compute in ms from the cached catalog.
            self.fallbackIcons = await Self.resolveFallbackIcons(
                sections: self.categorySections, catalog: Array(self.allStreamsCache.values))
            self.buildRows()
            self.loadEPGForAllChannels()
        }
        return true
    }

    private func saveCatalogCache() {
        guard let url = Self.catalogCacheURL else { return }
        let cache = CatalogCache(
            sections: categorySections.map { .init(name: $0.name, streams: $0.streams) },
            savedAt: Date())
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: url, options: .atomic)
            // Mirror to UserDefaults: tvOS purges Application Support at
            // will (and on reinstall), and this snapshot is only ~50KB —
            // the difference between instant and 6s first paint.
            if data.count < 400_000 {
                UserDefaults.standard.set(data, forKey: "livetv.catalogMirror")
            }
        }

        // Search reads this instead of the section mirror: the sections are
        // deduped to one feed per channel (great for the shelves), but search
        // wants every variant so "paramount" can return all its feeds and the
        // viewer can pick the right one. allStreamsCache holds the whitelisted
        // streams *before* dedupeVariants collapses them.
        let full = Array(allStreamsCache.values)
        if let fullData = try? JSONEncoder().encode(full), fullData.count < 800_000 {
            UserDefaults.standard.set(fullData, forKey: "livetv.fullCatalogMirror")
        }
    }

    private func loadAllData() {
        Task {
            do {
                Perf.mark("loadAllData begin")
                // Server timezone (for catch-up start times) + account limits.
                async let _ = XtreamAPI.shared.fetchAccountInfo()
                // Step 1: Load categories (fast)
                let allCats = try await XtreamAPI.shared.getCategories()
                Perf.mark("categories loaded (\(allCats.count))")

                // Step 2: Map categories to our sections
                var sectionCatIds: [(name: String, catIds: [String])] = []
                for section in Self.sectionOrder {
                    var ids: [String] = []
                    for cat in allCats {
                        let catName = cat.categoryName.uppercased()
                        if section.keywords.contains(where: { catName.contains($0) }) &&
                           (catName.hasPrefix("US") || catName.contains("4K") || catName.hasPrefix("GO")) {
                            ids.append(cat.categoryId)
                        }
                    }
                    if !ids.isEmpty {
                        sectionCatIds.append((name: section.name, catIds: ids))
                    }
                }

                // Step 3: Load each section's streams in parallel
                var freshSections: [(name: String, streams: [XtreamStream])] = []
                await withTaskGroup(of: (String, [XtreamStream]).self) { group in
                    for section in sectionCatIds {
                        group.addTask {
                            var allStreams: [XtreamStream] = []
                            for catId in section.catIds {
                                if let streams = try? await XtreamAPI.shared.getLiveStreams(categoryId: catId) {
                                    allStreams.append(contentsOf: streams)
                                }
                            }
                            return (section.name, allStreams)
                        }
                    }

                    for await (sectionName, streams) in group {
                        // Filter and cache
                        let junkPatterns = ["#####", "NO SIGNAL", "NO EVENT", "EVENT ONLY", "OFF AIR",
                                           "[OFFLINE]", "NOT AVAILABLE", "COMING SOON"]
                        let filtered = streams.filter { stream in
                            let upper = stream.name.uppercased()
                            if junkPatterns.contains(where: { upper.contains($0) }) { return false }
                            if upper.contains("|") {
                                let prefix = upper.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespaces) ?? ""
                                if prefix != "US" && prefix != "4K" && prefix != "GO" && !prefix.isEmpty { return false }
                            }
                            // Curate to the YouTube TV lineup — the provider
                            // firehose buried the channels anyone watches.
                            return ChannelLineup.isIncluded(stream.name)
                        }

                        for s in filtered { allStreamsCache[s.streamId] = s }

                        let deduped = dedupeVariants(filtered)
                        if !deduped.isEmpty {
                            freshSections.append((name: sectionName, streams: deduped))
                        }
                    }
                }
                categorySections = freshSections
                Perf.mark("sections loaded (\(freshSections.count))")

                // Live events load AFTER the page renders — ~25 category
                // fetches were blocking first paint for up to 20s, and the
                // parallel burst tripped the provider's anti-hammer (which
                // then slowed every stream start). Paced 4-at-a-time in the
                // background; the shelf pops in when ready.
                let eventCatIds = allCats.filter { cat in
                    let u = cat.categoryName.uppercased()
                    let prefixOK = u.hasPrefix("US") || u.hasPrefix("NA")
                        || u.hasPrefix("WORLD CUP") || u.hasPrefix("4K")
                    let kindOK = u.contains("PPV") || u.contains("EVENT")
                        || u.contains("PACKAGE") || u.contains("PASS") || u.contains(" VIP")
                    return prefixOK && kindOK
                }.map(\.categoryId)
                Task { [weak self] in
                    var freshEvents: [XtreamStream] = []
                    for chunk in stride(from: 0, to: eventCatIds.count, by: 4).map({
                        Array(eventCatIds[$0..<min($0 + 4, eventCatIds.count)])
                    }) {
                        await withTaskGroup(of: [XtreamStream].self) { group in
                            for cid in chunk {
                                group.addTask {
                                    (try? await XtreamAPI.shared.getLiveStreams(categoryId: cid)) ?? []
                                }
                            }
                            for await streams in group {
                                freshEvents.append(contentsOf: streams.filter { LiveEvents.isActive($0.name) })
                            }
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    guard let self else { return }
                    var seenEventIds = Set<Int>()
                    self.eventStreams = freshEvents
                        .filter { seenEventIds.insert($0.streamId).inserted }
                        .sorted { LiveEvents.sortKey($0.name) < LiveEvents.sortKey($1.name) }
                    self.refreshEventsRow()

                    // Fold PPV/event channels into the searchable catalog. They
                    // load on this later background pass, after saveCatalogCache
                    // already ran for the shelves — so add them and re-save the
                    // full mirror. Then hydrate their EPG so program text ("UFC
                    // 300", fighters named in the synopsis) becomes searchable,
                    // not just the channel name.
                    let events = self.eventStreams
                    for s in events { self.allStreamsCache[s.streamId] = s }
                    self.saveCatalogCache()
                    Task { await EPGStore.shared.hydrate(streams: events) }
                }

                // Resolve placeholder-logo fallbacks once, off-main, before
                // any card exists — cells receive their answer at configure.
                let order = Self.sectionOrder.map { $0.name }
                categorySections.sort { a, b in
                    (order.firstIndex(of: a.name) ?? 99) < (order.firstIndex(of: b.name) ?? 99)
                }
                // THE instant-load linchpin: this call was lost in a refactor,
                // so the snapshot never persisted and every launch paid the
                // 5-6s network path. Traces don't lie.
                saveCatalogCache()
                fallbackIcons = await Self.resolveFallbackIcons(
                    sections: categorySections, catalog: Array(allStreamsCache.values))

                removeSkeleton()
                buildRows()

                // Step 4: Load EPG for all channels
                loadEPGForAllChannels()

                #if DEBUG
                applyDebugHooks()
                #endif
            } catch {
                Log.error(.liveTV, "loadAllData: \(error)")
                removeSkeleton()
                showInlineError(error)
            }
        }
    }

    /// Finds a real logo for channels stuck with the provider's generic
    /// "4k.png" placeholder by borrowing the icon of a similarly-named
    /// channel. One catalog pass, off the main thread.
    private static func resolveFallbackIcons(
        sections: [(name: String, streams: [XtreamStream])],
        catalog: [XtreamStream]
    ) async -> [Int: URL] {
        await Task.detached(priority: .userInitiated) {
            let candidates: [(upper: String, icon: String)] = catalog.compactMap { s in
                guard let icon = s.streamIcon, !icon.lowercased().contains("/4k.png"),
                      !s.name.uppercased().hasPrefix("4K|") else { return nil }
                return (s.name.uppercased(), icon)
            }
            var result: [Int: URL] = [:]
            for section in sections {
                for stream in section.streams {
                    let iconStr = stream.streamIcon ?? ""
                    guard iconStr.lowercased().contains("/4k.png") else { continue }
                    let search = ChannelNames.clean(stream.name).uppercased()
                    guard !search.isEmpty else { continue }
                    if let match = candidates.first(where: { $0.upper.contains(search) }),
                       let url = URL(string: match.icon) {
                        result[stream.streamId] = url
                    }
                }
            }
            return result
        }.value
    }

    /// Render an inline error message in the content stack so a failed
    /// Live TV load isn't a silent empty screen.
    private func showInlineError(_ error: Error) {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = "Couldn't load channels.\n\(error.localizedDescription)"
        label.font = AppTheme.font(22)
        label.textColor = AppTheme.error
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 24),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Layout.screenPadding),
            label.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -Layout.trailingPadding),
            label.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -24)
        ])
        contentStack.addArrangedSubview(wrapper)
        sectionViews.append(wrapper)
    }

    /// Collapses quality/region variants ("ESPN HD", "ESPN 4K", "ESPN WEST")
    /// to one stream per channel, preserving encounter order.
    private func dedupeVariants(_ streams: [XtreamStream]) -> [XtreamStream] {
        var seen = Set<String>()
        var result: [XtreamStream] = []
        for stream in streams {
            if seen.insert(ChannelNames.base(stream.name)).inserted {
                result.append(stream)
            }
        }
        return result
    }

    // MARK: - Rows

    /// Builds the shelves once per data load. Everything after this mutates
    /// row *data* (setStreams / applyEPG) — the views and their recycled
    /// cells stay put, so there are no more full-page teardown storms.
    private func buildRows() {
        for v in sectionViews { v.removeFromSuperview() }
        sectionViews.removeAll()
        sectionRows.removeAll()
        favoritesRow = nil
        recentsRow = nil

        let favorites = makeRow(title: "My Channels")
        contentStack.addArrangedSubview(favorites)
        sectionViews.append(favorites)
        favoritesRow = favorites
        refreshFavoritesRow()

        let recents = makeRow(title: "Recently Watched")
        contentStack.addArrangedSubview(recents)
        sectionViews.append(recents)
        recentsRow = recents
        refreshRecentsRow()

        let recordings = makeRow(title: "Recordings")
        contentStack.addArrangedSubview(recordings)
        sectionViews.append(recordings)
        recordingsRow = recordings
        refreshRecordingsRow()

        let events = makeRow(title: "Live Events")
        contentStack.addArrangedSubview(events)
        sectionViews.append(events)
        eventsRow = events
        refreshEventsRow()

        for section in categorySections {
            let row = makeRow(title: section.name)
            contentStack.addArrangedSubview(row)
            sectionViews.append(row)
            sectionRows.append(row)
        }
        applySearchFilter()
        Perf.mark("buildRows done (\(categorySections.count) sections)")

        #if DEBUG
        if ProcessInfo.processInfo.environment["PRIME_TEST_DVR"] == "1", !dvrTestFired {
            dvrTestFired = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self,
                      let stream = self.categorySections.flatMap(\.streams).first(where: { $0.hasArchive }) else {
                    Perf.mark("TEST dvr: no archive channel")
                    return
                }
                let now = Date()
                func prog(_ title: String, _ from: TimeInterval, _ to: TimeInterval) -> LiveProgram {
                    LiveProgram(title: title, desc: nil,
                                start: now.addingTimeInterval(from), end: now.addingTimeInterval(to))
                }
                DVRStore.add(stream: stream, program: prog("Test Ready", -7200, -3600))
                DVRStore.add(stream: stream, program: prog("Test Recording", -600, 1200))
                DVRStore.add(stream: stream, program: prog("Test Scheduled", 3600, 7200))
                DVRStore.add(stream: stream, program: prog("Test Expired", -86400 * 9, -86400 * 9 + 3600))
                // Dedupe: re-adding the same program must be a no-op.
                DVRStore.add(stream: stream, program: prog("Test Ready", -7200, -3600))
                Perf.mark("TEST dvr seeded count=\(DVRStore.all().count) states=\(DVRStore.all().map(\.stateLabel).joined(separator: ","))")
                if ProcessInfo.processInfo.environment["PRIME_TEST_DVR_OPEN"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        self?.dvrTapped()
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["PRIME_BOOT_PLAY_FIRST"] == "1", !bootPlayFired {
            bootPlayFired = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let first = self.categorySections.first?.streams.first else { return }
                Perf.mark("TEST auto-play \(first.streamId)")
                self.playStream(first)
            }
        }
        #endif

        // Seed the billboard before any card takes focus: last watched, or
        // the first channel on the page.
        hero.isHidden = false
        let seed = RecentChannels.load().first
            ?? categorySections.first?.streams.first
        if let seed {
            heroShow(seed, cleanName: ChannelNames.clean(seed.name),
                     program: epgCache[seed.streamId])
        }
    }

    private func makeRow(title: String) -> LiveTVRowView {
        let row = LiveTVRowView(title: title)
        row.onSelect = { [weak self] stream in self?.playStream(stream) }
        row.onFocusStream = { [weak self] stream, name, program in
            self?.heroShow(stream, cleanName: name, program: program)
        }
        row.onLongPress = { [weak self] stream in self?.presentChannelMenu(for: stream) }
        return row
    }

    /// My Channels — favorites pinned above everything, Hulu-style.
    private func refreshFavoritesRow() {
        guard let favoritesRow else { return }
        let streams = LiveFavorites.load()
        favoritesRow.setStreams(streams, fallbackIcons: fallbackIcons)
        favoritesRow.isHidden = streams.isEmpty
        favoritesRow.applyEPG(epgCache)
    }

    private func heroShow(_ stream: XtreamStream, cleanName: String, program: LiveProgram?) {
        let pair = EPGStore.shared.nowNext(forStream: stream.streamId)
        hero.update(stream: stream, cleanName: cleanName,
                    now: program ?? pair.now, next: pair.next,
                    fallbackIcon: fallbackIcons[stream.streamId])
    }

    // MARK: - Channel actions (long-press)

    /// Watch Live / Start Over / My Channels — Apple's canonical live action
    /// set, minus Record.
    private func presentChannelMenu(for stream: XtreamStream) {
        if stream.streamId <= -1000, let rec = recording(forStub: stream.streamId) {
            presentRecordingMenu(rec)
            return
        }
        let cleanName = ChannelNames.clean(stream.name)
        var actions: [PrimeActionSheet.Action] = []
        actions.append(.init("Watch Live") { [weak self] in self?.playStream(stream) })

        if stream.hasArchive, let program = EPGStore.shared.current(forStream: stream.streamId) {
            actions.append(.init("Start Over — \(program.title)") { [weak self] in
                self?.playTimeshift(stream, program: program)
            })
            let recorded = DVRStore.isRecorded(streamId: stream.streamId, start: program.start)
            actions.append(.init(recorded ? "Recorded — \(program.title)" : "Record — \(program.title)") {
                if !recorded { DVRStore.add(stream: stream, program: program) }
            })
        }

        let isFavorite = LiveFavorites.isFavorite(stream.streamId)
        actions.append(.init(isFavorite ? "Remove from My Channels" : "Add to My Channels") {
            LiveFavorites.toggle(stream)
        })

        let feeds = ChannelFeeds.variants(of: stream, in: XtreamAPI.shared.cachedCatalog())
        if feeds.count > 1 {
            let savedId = ChannelFeedPreference.saved(forBase: stream.name)
            let current = feeds.first(where: { $0.stream.streamId == savedId })
                .map { $0.isVerified ? "\($0.displayLabel)" : $0.displayLabel }
                ?? feeds.first.map { $0.isVerified ? "Auto · \($0.displayLabel)" : "Auto" }
                ?? "Auto"
            actions.append(.init("Quality — \(current)") { [weak self] in
                self?.presentFeedMenu(for: stream, feeds: feeds, savedId: savedId)
            })
        }
        actions.append(.init("Cancel", style: .muted))
        presentPrimeSheet(title: cleanName, actions: actions)
    }

    /// Feed picker: Auto re-enables best-available, a specific feed is
    /// remembered for this channel and tunes immediately.
    private func presentFeedMenu(for stream: XtreamStream, feeds: [ChannelFeed], savedId: Int?) {
        let base = stream.name
        var actions: [PrimeActionSheet.Action] = []
        let autoMark = savedId == nil ? "Auto — best available (on)" : "Auto — best available"
        actions.append(.init(autoMark) { [weak self] in
            ChannelFeedPreference.clear(forBase: base)
            self?.playStream(stream)
        })
        for feed in feeds.prefix(10) {
            let mark = feed.stream.streamId == savedId ? " (your pick)" : ""
            var title: String
            if feed.isAffiliate {
                title = feed.displayLabel
                if feed.verified == nil { title += " — not yet verified" }
            } else if let v = feed.verified {
                title = "\(v.resolutionClass) · verified \(v.width)×\(v.height)"
                if feed.isMislabeled { title += " (labeled \(feed.label))" }
            } else {
                title = "Reported \(feed.label) — not yet verified"
            }
            actions.append(.init("\(title) — \(feed.stream.name)\(mark)") { [weak self] in
                ChannelFeedPreference.set(streamId: feed.stream.streamId, forBase: base)
                self?.playStream(stream)
            })
        }
        actions.append(.init("Cancel", style: .muted))
        presentPrimeSheet(title: "\(ChannelNames.clean(stream.name)) — Quality",
                          message: "Your pick is remembered for this channel.",
                          actions: actions)
    }

    /// Catch-up playback: a bounded, seekable stream from the program start.
    func playTimeshift(_ stream: XtreamStream, program: LiveProgram) {
        guard let url = XtreamAPI.shared.timeshiftURL(
            streamId: stream.streamId, start: program.start,
            durationMinutes: program.durationMinutes) else { return }
        hero.stopPreview()
        hero.setOnscreen(false)
        RecentChannels.record(stream)
        needsRecentsRefresh = true
        let playerVC = LiveTVPlayerViewController(vod: .init(
            url: url, itemId: nil, title: program.title,
            startPositionTicks: 0, item: nil, nextEpisode: nil, onPlayNext: nil))
        presentationHost.present(playerVC, animated: true)
    }

    /// The billboard only streams while it's actually visible.
    private func updateHeroVisibility() {
        guard !hero.isHidden else { return }
        let heroBottom = hero.convert(hero.bounds, to: scrollView).maxY
        hero.setOnscreen(heroBottom - scrollView.contentOffset.y > 90)
    }

    /// Feeds each section row its (possibly search-filtered) channels.
    private func applySearchFilter() {
        let q = searchQuery.lowercased()
        for (section, row) in zip(categorySections, sectionRows) {
            var filtered = q.isEmpty
                ? section.streams
                : section.streams.filter { ChannelNames.clean($0.name).lowercased().contains(q) }
            if section.name == "4K Ultra HD" {
                // The 4K shelf is a promise: a feed the decoder has measured
                // below 4K doesn't belong on it, whatever its name claims.
                filtered = filtered.filter { stream in
                    guard let v = VerifiedQualityStore.lookup(streamId: stream.streamId) else { return true }
                    return v.rank <= 0.5
                }
            }
            row.setStreams(filtered, fallbackIcons: fallbackIcons)
            row.isHidden = filtered.isEmpty
            row.applyEPG(epgCache)
        }
        refreshEventsRow()
    }

    /// Recents change on every play; only this row's data moves.
    private func refreshRecentsRow() {
        guard let recentsRow else { return }
        var streams = RecentChannels.load()
        if streams.isEmpty {
            streams = recentChannelIds.compactMap { allStreamsCache[$0] }
        }
        recentsRow.setStreams(Array(streams.prefix(10)), fallbackIcons: fallbackIcons)
        recentsRow.isHidden = streams.isEmpty
        recentsRow.applyEPG(epgCache)
    }

    // MARK: - Batch EPG Loading

    private func loadEPGForAllChannels() {
        epgLoadTask?.cancel()

        // Everything on the page (plus favorites/recents) registers with the
        // guide store so one xmltv fetch covers it all.
        var allStreams = categorySections.flatMap { $0.streams }
        allStreams.append(contentsOf: LiveFavorites.load())
        allStreams.append(contentsOf: RecentChannels.load())
        EPGStore.shared.register(streams: allStreams)

        epgLoadTask = Task { [weak self] in
            let ok = await EPGStore.shared.ensureFresh()
            Perf.mark("epg ensureFresh -> \(ok)")
            guard let self, !Task.isCancelled else { return }

            if ok {
                self.applyGuideToPage()
            }

            // Sweep the per-channel path whenever coverage is thin — the
            // store can answer "true" from a partial disk snapshot (e.g. one
            // saved mid-403-storm), and channels it misses would otherwise
            // sit program-less until the next full xmltv succeeds.
            var missing: [Int] = []
            var seen = Set<Int>()
            for id in self.recentChannelIds where seen.insert(id).inserted {
                if EPGStore.shared.current(forStream: id) == nil { missing.append(id) }
            }
            for stream in allStreams where seen.insert(stream.streamId).inserted {
                if EPGStore.shared.current(forStream: stream.streamId) == nil {
                    missing.append(stream.streamId)
                }
            }
            let coverage = seen.isEmpty ? 1 : Double(seen.count - missing.count) / Double(seen.count)
            if !ok || coverage < 0.5 {
                // Brief stagger so the first preview connect goes out
                // first; program data IS the page's perceived "loaded".
                if ok { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                guard !Task.isCancelled else { return }
                Perf.mark("fallback sweep begin (coverage \(Int(coverage * 100))%)")
                if !ok { Log.error(.liveTV, "xmltv unavailable — falling back to per-channel EPG") }
                else { Log.info(.liveTV, "EPG coverage \(Int(coverage * 100))% — sweeping per-channel fallback") }
                await XtreamAPI.shared.fetchCurrentPrograms(streamIds: missing.isEmpty ? Array(seen) : missing) { [weak self] delta in
                    for (id, entry) in delta {
                        EPGStore.shared.mergeFallback(streamId: id, entries: [entry])
                    }
                    self?.applyGuideToPage()
                }
            }
        }
    }

    /// Pulls current programs for every stream on the page out of the store
    /// and pushes them onto rows, cards, and the billboard.
    private func applyGuideToPage() {
        var delta: [Int: LiveProgram] = [:]
        var streams = categorySections.flatMap { $0.streams }
        streams.append(contentsOf: LiveFavorites.load())
        streams.append(contentsOf: RecentChannels.load())
        for stream in streams {
            if let program = EPGStore.shared.current(forStream: stream.streamId) {
                delta[stream.streamId] = program
            }
        }
        guard !delta.isEmpty else { return }
        epgCache.merge(delta) { _, new in new }
        favoritesRow?.applyEPG(delta)
        recentsRow?.applyEPG(delta)
        sectionRows.forEach { $0.applyEPG(delta) }
        let pair = EPGStore.shared.nowNext(forStream: hero.currentStreamId)
        if pair.now != nil || pair.next != nil {
            hero.updatePrograms(now: pair.now, next: pair.next)
        }
    }

    // MARK: - Actions

    #if DEBUG
    /// Audit doors for the simulator (whose key routing is unreliable):
    /// SIMCTL_CHILD_PRIME_SEED_FAVORITES=1, PRIME_BOOT_GUIDE=1,
    /// PRIME_BOOT_QUERY=<text>.
    private func applyDebugHooks() {
        let env = ProcessInfo.processInfo.environment
        if env["PRIME_SEED_FAVORITES"] != nil, LiveFavorites.load().isEmpty {
            for stream in (categorySections.first?.streams.prefix(4) ?? []) {
                LiveFavorites.toggle(stream)
            }
        }
        if env["PRIME_BOOT_GUIDE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.guideTapped()
            }
        }
        if let q = env["PRIME_BOOT_QUERY"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak self] in
                guard let self else { return }
                let hits = EPGStore.shared.searchPrograms(query: q)
                let results = LiveSearchResultsViewController(
                    query: q,
                    hits: hits.compactMap { hit in
                        self.resolveStream(hit.streamId).map { ($0, hit.program) }
                    },
                    onPlayLive: { [weak self] stream in self?.playStream(stream) },
                    onPlayTimeshift: { [weak self] stream, program in
                        self?.playTimeshift(stream, program: program)
                    }
                )
                (self.parent as? RootViewController)?.showDetail(results)
            }
        }
    }
    #endif

    private func resolveStream(_ streamId: Int) -> XtreamStream? {
        allStreamsCache[streamId]
            ?? LiveFavorites.load().first(where: { $0.streamId == streamId })
            ?? RecentChannels.load().first(where: { $0.streamId == streamId })
    }

    @objc private func dvrTapped() {
        let dvr = DVRViewController(
            onPlay: { [weak self] rec in self?.openRecording(rec) })
        (parent as? RootViewController)?.showDetail(dvr)
    }

    @objc private func guideTapped() {
        let guide = GuideViewController(
            sections: categorySections,
            fallbackIcons: fallbackIcons,
            onPlayLive: { [weak self] stream in self?.playStream(stream) },
            onPlayTimeshift: { [weak self] stream, program in self?.playTimeshift(stream, program: program) }
        )
        (parent as? RootViewController)?.showDetail(guide)
    }

    @objc private func searchTapped() {
        // One search to rule them all — the navbar search now covers
        // movies, shows, channels and programs.
        (parent as? RootViewController)?.navigateTo(.search)
    }

    /// When the Guide or search results are pushed, THIS page is hidden —
    /// and UIKit silently refuses to present from a hidden view controller.
    /// The root is always in the window.
    private var presentationHost: UIViewController {
        (parent as? RootViewController) ?? self
    }

    private func playStream(_ stream: XtreamStream) {
        // Recordings shelf stubs carry negative ids — route to the DVR.
        if stream.streamId <= -1000, let rec = recording(forStub: stream.streamId) {
            openRecording(rec)
            return
        }
        // Auto-best: tune the user's saved feed for this channel, or the
        // best-quality variant the provider carries (4K > FHD > HD > SD).
        let resolved = ChannelFeedPreference.resolve(stream, catalog: XtreamAPI.shared.cachedCatalog())
        if resolved.streamId != stream.streamId {
            EPGStore.shared.register(streams: [resolved])
            Log.info(.liveTV, "feed resolve: \(stream.streamId) -> \(resolved.streamId)")
        }
        hero.stopPreview()
        hero.setOnscreen(false)
        RecentChannels.record(stream)
        needsRecentsRefresh = true
        // Gather all visible streams for channel surfing
        let allVisible = categorySections.flatMap { $0.streams }
        let playerVC = LiveTVPlayerViewController(
            stream: resolved, channels: allVisible,
            cleanName: { ChannelNames.clean($0.name) }
        )
        playerVC.onChannelChanged = { [weak self] s in
            RecentChannels.record(s)
            self?.needsRecentsRefresh = true
        }
        playerVC.onDismiss = { [weak self] in
            self?.reseedHeroToLastPlayed()
        }
        presentationHost.present(playerVC, animated: true)
    }

    /// Back from the player: the billboard is the channel just watched —
    /// it only changes when focus highlights a different channel.
    private func reseedHeroToLastPlayed() {
        guard let last = RecentChannels.load().first else { return }
        let nowNext = EPGStore.shared.nowNext(forStream: last.streamId)
        hero.update(stream: last, cleanName: ChannelNames.clean(last.name),
                    now: nowNext.now, next: nowNext.next,
                    fallbackIcon: fallbackIcons[last.streamId])
        hero.setOnscreen(true)
        refreshRecentsRow()
    }

    /// Virtual-DVR shelf. Each recording is a stub stream whose negative
    /// id indexes back into shownRecordings; playback goes through the
    /// provider's catch-up archive.
    private func refreshRecordingsRow() {
        guard let row = recordingsRow else { return }
        shownRecordings = DVRStore.all()
        let stubs = shownRecordings.enumerated().map { index, rec in
            XtreamStream(name: rec.channelName, streamId: -(index + 1000),
                         streamIcon: rec.streamIcon, categoryId: nil,
                         epgChannelId: nil, tvArchive: 1, tvArchiveDuration: nil)
        }
        row.setStreams(stubs, fallbackIcons: fallbackIcons, names: { [weak self] stub in
            guard let self, let rec = self.recording(forStub: stub.streamId) else { return stub.name }
            return "\(rec.title) · \(rec.stateLabel)"
        })
        row.isHidden = stubs.isEmpty
    }

    private func recording(forStub stubId: Int) -> DVRRecording? {
        let index = -stubId - 1000
        guard shownRecordings.indices.contains(index) else { return nil }
        return shownRecordings[index]
    }

    /// Plays or manages a recording depending on its state.
    private func openRecording(_ rec: DVRRecording) {
        let program = LiveProgram(title: rec.title, desc: rec.desc, start: rec.start, end: rec.end)
        let stub = XtreamStream(name: rec.channelName, streamId: rec.streamId,
                                streamIcon: rec.streamIcon, categoryId: nil,
                                epgChannelId: nil, tvArchive: 1, tvArchiveDuration: nil)
        switch rec.state {
        case .available, .recording:
            playTimeshift(stub, program: program)
        case .scheduled:
            presentPrimeSheet(
                title: rec.title,
                message: "Scheduled — airs \(XtreamAPI.epgDisplayFormatter.string(from: rec.start)). It becomes watchable the moment it starts.",
                actions: [
                    .init("Remove Recording", style: .destructive) { DVRStore.remove(rec) },
                    .init("Close", style: .muted)
                ])
        case .expired:
            presentPrimeSheet(
                title: rec.title,
                message: "This aired more than \(rec.archiveDays) days ago and has left the channel's archive.",
                actions: [
                    .init("Remove", style: .destructive) { DVRStore.remove(rec) },
                    .init("Keep", style: .muted)
                ])
        }
    }

    private func presentRecordingMenu(_ rec: DVRRecording) {
        var actions: [PrimeActionSheet.Action] = []
        if rec.state == .available || rec.state == .recording {
            actions.append(.init("Play") { [weak self] in self?.openRecording(rec) })
        }
        actions.append(.init("Delete Recording", style: .destructive) { DVRStore.remove(rec) })
        actions.append(.init("Cancel", style: .muted))
        presentPrimeSheet(title: rec.title, actions: actions)
    }

    /// Live Events shelf: searchable by raw name and parsed title, hidden
    /// when nothing is on.
    private func refreshEventsRow() {
        guard let row = eventsRow else { return }
        let q = searchQuery.lowercased()
        let visible = q.isEmpty ? eventStreams : eventStreams.filter {
            $0.name.lowercased().contains(q)
                || LiveEvents.displayName($0.name).lowercased().contains(q)
        }
        row.setStreams(visible, fallbackIcons: fallbackIcons,
                       names: { LiveEvents.displayName($0.name) })
        row.isHidden = visible.isEmpty
    }
}

extension LiveTVViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateHeroVisibility()
    }
}


// MARK: - Live events

/// Detection and labeling for the provider's per-game event feeds. Their
/// names ARE the schedule: "LIVE | NYK - KNICKS VS SAS - SPURS | Wed 10 Jun
/// 19:30 EDT (US) | …", "NBA 01 : Spurs @ Knicks // ET Mon 7:15pm",
/// "LIVE EVENT 01 - 5:30pm Money in the Bank". Empty slots ("NBA 02 :",
/// "- NO EVENT STREAMING -") stay hidden.
enum LiveEvents {

    private static let junk = ["NO EVENT", "COMING SOON", "#####", "OFF AIR",
                               "ENDED", "NO SIGNAL", "NOT AVAILABLE"]

    static func isActive(_ name: String) -> Bool {
        let u = name.uppercased().trimmingCharacters(in: .whitespaces)
        for j in junk where u.contains(j) { return false }
        if u.hasPrefix("LIVE |") || u.hasPrefix("LIVE|") { return true }
        if u.hasPrefix("LIVE EVENT"), u.count > 16 { return true }
        if let r = u.range(of: #"^[A-Z+ ]{2,10}\d{1,3} ?: *"#, options: .regularExpression) {
            return !u[r.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty
        }
        if u.range(of: #"^[A-Z]{2,8} \| ?\d{1,3} ?- ?\S"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// "LIVE |"-tier feeds (in progress now) lead the shelf.
    static func sortKey(_ name: String) -> String {
        let u = name.uppercased()
        return (u.hasPrefix("LIVE |") || u.hasPrefix("LIVE|") ? "0" : "1") + u
    }

    /// Card title parsed from the feed name: matchup first, kickoff second.
    static func displayName(_ name: String) -> String {
        let u = name.uppercased()
        if u.hasPrefix("LIVE |") || u.hasPrefix("LIVE|") {
            let segs = name.components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if segs.count >= 3 { return "\(segs[1]) · \(segs[2])" }
            if segs.count == 2 { return segs[1] }
        }
        if u.hasPrefix("LIVE EVENT"), let dash = name.range(of: " - ") {
            return String(name[dash.upperBound...])
        }
        if let r = name.range(of: #"^[A-Za-z+ ]{2,10}\d{1,3} ?: *"#,
                              options: [.regularExpression, .caseInsensitive]) {
            let payload = String(name[r.upperBound...])
            let parts = payload.components(separatedBy: "//")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let et = parts.dropFirst().first(where: { $0.uppercased().hasPrefix("ET ") })
            return et.map { "\(parts[0]) · \($0)" } ?? parts[0]
        }
        return ChannelNames.clean(name)
    }
}
