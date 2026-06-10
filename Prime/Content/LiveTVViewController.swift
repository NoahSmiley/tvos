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
    /// generic placeholder — computed once per data load, off the main
    /// thread (was an O(catalog) scan per card, per rebuild).
    private var fallbackIcons: [Int: URL] = [:]
    private var skeletonView: UIView?
    private var searchQuery = ""

    /// streamId -> current program, merged from EPG batch deltas. Survives
    /// rebuilds: freshly built cards get it re-applied immediately instead
    /// of reverting to bare channel names (the old write-only-cache bug).
    private var epgCache: [Int: XtreamEPGEntry] = [:]
    private var epgLoadTask: Task<Void, Never>?

    /// Direct streamId -> card lookups, so EPG deltas touch exactly the
    /// cards they name instead of recursively walking the whole view tree.
    private var sectionCardsByStream: [Int: [LiveTVCard]] = [:]
    private var recentCardsByStream: [Int: LiveTVCard] = [:]
    private var recentsContainer: UIView?

    /// Set when playback changes the recently-watched order; on return only
    /// the recents row is rebuilt — not all ~800 cards (the old behavior).
    private var needsRecentsRefresh = false

    private var recentChannelIds: [Int] {
        UserDefaults.standard.array(forKey: PrimeKeys.recentChannels) as? [Int] ?? []
    }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { epgLoadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupLayout()
        showSkeleton()
        loadAllData()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Returning from playback (or a tab revisit) must not rebuild the
        // whole page — only the recents row, and only when it changed.
        if needsRecentsRefresh, !categorySections.isEmpty {
            needsRecentsRefresh = false
            refreshRecentsSection()
        }
    }

    /// Entering this page lands on the first channel card — a geometric focus
    /// search can fail here because the nearest cards sit under the expanded
    /// nav rail.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let card = firstFocusableCard() { return [card] }
        return super.preferredFocusEnvironments
    }

    private func firstFocusableCard() -> UIView? {
        var queue: [UIView] = sectionViews
        while !queue.isEmpty {
            let v = queue.removeFirst()
            if v is LiveTVCard { return v }
            queue.append(contentsOf: v.subviews)
        }
        return nil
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

        NSLayoutConstraint.activate([
            headerRow.heightAnchor.constraint(equalToConstant: 56),
            titleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: Layout.screenPadding),
            titleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            searchButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -Layout.trailingPadding),
            searchButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            searchButton.widthAnchor.constraint(equalToConstant: 320),
            searchButton.heightAnchor.constraint(equalToConstant: 50)
        ])
        contentStack.addArrangedSubview(headerRow)
    }

    // MARK: - Skeleton

    private func showSkeleton() {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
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
            title.topAnchor.constraint(equalTo: wrapper.topAnchor),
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

    private func loadAllData() {
        Task {
            do {
                // Step 1: Load categories (fast)
                let allCats = try await XtreamAPI.shared.getCategories()

                // Step 2: Map categories to our sections
                var sectionCatIds: [(name: String, catIds: [String])] = []
                for section in Self.sectionOrder {
                    var ids: [String] = []
                    for cat in allCats {
                        let catName = cat.categoryName.uppercased()
                        if section.keywords.contains(where: { catName.contains($0) }) &&
                           (catName.hasPrefix("US") || catName.contains("4K")) {
                            ids.append(cat.categoryId)
                        }
                    }
                    if !ids.isEmpty {
                        sectionCatIds.append((name: section.name, catIds: ids))
                    }
                }

                // Step 3: Load each section's streams in parallel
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
                                if prefix != "US" && prefix != "4K" && !prefix.isEmpty { return false }
                            }
                            return true
                        }

                        for s in filtered { allStreamsCache[s.streamId] = s }

                        let deduped = dedupeVariants(filtered)
                        if !deduped.isEmpty {
                            categorySections.append((name: sectionName, streams: deduped))
                        }
                    }
                }

                // Resolve placeholder-logo fallbacks once, off-main, before
                // any card exists — cards receive their answer at init.
                let order = Self.sectionOrder.map { $0.name }
                categorySections.sort { a, b in
                    (order.firstIndex(of: a.name) ?? 99) < (order.firstIndex(of: b.name) ?? 99)
                }
                fallbackIcons = await Self.resolveFallbackIcons(
                    sections: categorySections, catalog: Array(allStreamsCache.values))

                // Build the UI once after all sections land. Rebuilding per
                // arrival tore down and recreated every card (hundreds of
                // views) for each of the ~8 sections — thousands of focus
                // environments churning while the user tried to navigate.
                removeSkeleton()
                rebuildUI()

                // Step 4: Load EPG for all channels
                loadEPGForAllChannels()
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

    // MARK: - UI Building

    private func rebuildUI() {
        // If the rebuild fires while a channel card is focused, tearing down
        // the views drops focus to an unpredictable element. Detect that case
        // so we can re-resolve focus deterministically after rebuilding.
        let hadFocusInContent = isViewLoaded && sectionViews.contains { $0.containsFocusedView }

        // Cancel in-flight logo loads — discarded cards must not keep
        // downloading behind the new hierarchy.
        sectionCardsByStream.values.forEach { $0.forEach { $0.cancelLoad() } }
        recentCardsByStream.values.forEach { $0.cancelLoad() }
        sectionCardsByStream.removeAll()
        recentCardsByStream.removeAll()
        recentsContainer = nil

        // Remove old sections
        for v in sectionViews { v.removeFromSuperview() }
        sectionViews.removeAll()

        // Recently Watched
        if let rc = buildRecentSection() {
            contentStack.addArrangedSubview(rc)
            sectionViews.append(rc)
            recentsContainer = rc
        }

        // Category sections
        for section in categorySections {
            var filtered = section.streams
            if !searchQuery.isEmpty {
                let q = searchQuery.lowercased()
                filtered = filtered.filter { ChannelNames.clean($0.name).lowercased().contains(q) }
            }
            guard !filtered.isEmpty else { continue }

            let sectionView = buildSection(title: section.name, streams: filtered)
            contentStack.addArrangedSubview(sectionView)
            sectionViews.append(sectionView)
        }

        // New cards start blank — hand them the program data we already have.
        applyStoredEPG()

        // We removed the previously-focused card; ask the focus engine to
        // re-resolve to the first focusable item in the new hierarchy rather
        // than leaving focus stranded on the sidebar.
        if hadFocusInContent {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    /// Tears down and rebuilds ONLY the Recently Watched row — returning from
    /// playback must not pay for hundreds of category cards that didn't change.
    private func refreshRecentsSection() {
        recentCardsByStream.values.forEach { $0.cancelLoad() }
        recentCardsByStream.removeAll()
        if let old = recentsContainer {
            sectionViews.removeAll { $0 === old }
            old.removeFromSuperview()
            recentsContainer = nil
        }
        if let rc = buildRecentSection() {
            // Index 0 is the fixed page header.
            contentStack.insertArrangedSubview(rc, at: 1)
            sectionViews.insert(rc, at: 0)
            recentsContainer = rc
            applyStoredEPG()
        }
    }

    private func buildSection(title: String, streams: [XtreamStream]) -> UIView {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.attributedText = AppTheme.sectionHeader(title)
        label.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)

        let countLabel = UILabel()
        countLabel.text = "\(streams.count) channels"
        countLabel.font = AppTheme.font(20)
        countLabel.textColor = UIColor(white: 0.4, alpha: 1)
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(countLabel)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.clipsToBounds = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(scroll)

        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 36
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)

        for stream in streams {
            let cleanName = ChannelNames.clean(stream.name)
            let card = LiveTVCard(stream: stream, cleanName: cleanName,
                                  fallbackIconURL: fallbackIcons[stream.streamId])
            card.onSelect = { [weak self] in
                self?.playStream(stream, title: cleanName)
            }
            row.addArrangedSubview(card)
            sectionCardsByStream[stream.streamId, default: []].append(card)
        }

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Layout.screenPadding),
            countLabel.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 12),
            countLabel.bottomAnchor.constraint(equalTo: label.bottomAnchor, constant: -2),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16),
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

        // Reachable by vertical moves from any horizontal position.
        wrapper.addRowFocusGuide(over: scroll, preferring: [scroll])

        return wrapper
    }

    private func buildRecentSection() -> UIView? {
        // Snapshots persist name/icon, so this renders with zero network and
        // zero catalog lookups; legacy id-only recents fall back to the
        // in-memory catalog from this session's load.
        var streams = RecentChannels.load()
        if streams.isEmpty {
            streams = recentChannelIds.compactMap { allStreamsCache[$0] }
        }
        guard !streams.isEmpty else { return nil }

        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.attributedText = AppTheme.sectionHeader("Recently Watched")
        label.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.clipsToBounds = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(scroll)

        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 36
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)

        for stream in streams.prefix(10) {
            let cleanName = ChannelNames.clean(stream.name)
            let card = LiveTVCard(stream: stream, cleanName: cleanName,
                                  fallbackIconURL: fallbackIcons[stream.streamId])
            card.onSelect = { [weak self] in
                self?.playStream(stream, title: cleanName)
            }
            row.addArrangedSubview(card)
            recentCardsByStream[stream.streamId] = card
        }

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: Layout.screenPadding),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16),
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

        // Reachable by vertical moves from any horizontal position.
        wrapper.addRowFocusGuide(over: scroll, preferring: [scroll])

        return wrapper
    }

    // MARK: - Batch EPG Loading

    private func loadEPGForAllChannels() {
        epgLoadTask?.cancel()

        // Recently watched first, then every visible stream — deduped.
        var streamIds: [Int] = []
        var seen = Set<Int>()
        for id in recentChannelIds where seen.insert(id).inserted {
            streamIds.append(id)
        }
        for section in categorySections {
            for stream in section.streams where seen.insert(stream.streamId).inserted {
                streamIds.append(stream.streamId)
            }
        }

        epgLoadTask = Task { [weak self] in
            await XtreamAPI.shared.fetchCurrentPrograms(streamIds: streamIds) { delta in
                guard let self else { return }
                self.epgCache.merge(delta) { _, new in new }
                // Deltas touch exactly the cards they name.
                for id in delta.keys {
                    self.sectionCardsByStream[id]?.forEach { $0.updateEPG(from: delta) }
                    self.recentCardsByStream[id]?.updateEPG(from: delta)
                }
            }
        }
    }

    /// Pushes everything already in the EPG cache onto current cards —
    /// called after rebuilds so program titles/progress survive navigation.
    private func applyStoredEPG() {
        guard !epgCache.isEmpty else { return }
        for (id, cards) in sectionCardsByStream where epgCache[id] != nil {
            cards.forEach { $0.updateEPG(from: epgCache) }
        }
        for (id, card) in recentCardsByStream where epgCache[id] != nil {
            card.updateEPG(from: epgCache)
        }
    }

    // MARK: - Actions

    @objc private func searchTapped() {
        let alert = UIAlertController(title: "Search Channels", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Channel name..."
            field.text = self.searchQuery
        }
        alert.addAction(UIAlertAction(title: "Search", style: .default) { [weak self] _ in
            self?.searchQuery = alert.textFields?.first?.text ?? ""
            self?.rebuildUI()
        })
        alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            self?.searchQuery = ""
            self?.rebuildUI()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func playStream(_ stream: XtreamStream, title: String) {
        RecentChannels.record(stream)
        needsRecentsRefresh = true
        // Gather all visible streams for channel surfing
        let allVisible = categorySections.flatMap { $0.streams }
        let playerVC = LiveTVPlayerViewController(
            stream: stream, channels: allVisible,
            cleanName: { ChannelNames.clean($0.name) }
        )
        playerVC.onChannelChanged = { [weak self] s in
            RecentChannels.record(s)
            self?.needsRecentsRefresh = true
        }
        present(playerVC, animated: true)
    }
}
