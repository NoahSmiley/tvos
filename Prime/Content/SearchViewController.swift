import UIKit

final class SearchViewController: UIViewController {

    private let searchContainerVC: UISearchContainerViewController
    private let searchController: UISearchController
    private let resultsController = SearchResultsController()
    private var searchTask: Task<Void, Never>?

    override init(nibName: String?, bundle: Bundle?) {
        searchController = UISearchController(searchResultsController: resultsController)
        searchContainerVC = UISearchContainerViewController(searchController: searchController)
        super.init(nibName: nibName, bundle: bundle)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { searchTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.background
        observeBackgroundTheme { [weak self] color in self?.view.backgroundColor = color }

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Movies, Shows, Live TV..."

        resultsController.onSelect = { [weak self] item in
            if let rootVC = self?.parent as? RootViewController {
                let vc: UIViewController = item.type == "BoxSet"
                    ? CollectionViewController(item: item)
                    : DetailViewController(item: item)
                rootVC.showDetail(vc)
            }
        }
        resultsController.onSelectChannel = { [weak self] stream in
            self?.playLive(stream)
        }
        resultsController.onSelectRecording = { [weak self] rec in
            guard let self else { return }
            switch rec.state {
            case .available, .recording:
                guard let url = XtreamAPI.shared.timeshiftURL(
                    streamId: rec.streamId, start: rec.start,
                    durationMinutes: max(30, Int(rec.end.timeIntervalSince(rec.start) / 60) + 10)) else { return }
                let player = LiveTVPlayerViewController(vod: .init(
                    url: url, itemId: nil, title: rec.title,
                    startPositionTicks: 0, item: nil, nextEpisode: nil, onPlayNext: nil))
                (self.parent as? RootViewController)?.present(player, animated: true)
            case .scheduled:
                self.presentPrimeSheet(title: rec.title,
                                       message: "Scheduled — airs \(XtreamAPI.epgDisplayFormatter.string(from: rec.start)).",
                                       actions: [.init("Close", style: .muted)])
            case .expired:
                self.presentPrimeSheet(title: rec.title,
                                       message: "This recording has left the channel's archive.",
                                       actions: [.init("Remove", style: .destructive) { DVRStore.remove(rec) },
                                                 .init("Close", style: .muted)])
            }
        }
        resultsController.onSelectProgram = { [weak self] stream, program in
            guard let self else { return }
            if !program.isPast, !program.isOnNow {
                // Future: offer to record it.
                let f = XtreamAPI.epgDisplayFormatter
                var actions: [PrimeActionSheet.Action] = []
                if stream.hasArchive {
                    let recorded = DVRStore.isRecorded(streamId: stream.streamId, start: program.start)
                    actions.append(.init(recorded ? "Recorded" : "Record") {
                        if !recorded { DVRStore.add(stream: stream, program: program) }
                    })
                }
                actions.append(.init("Watch Channel Live") { [weak self] in self?.playLive(stream) })
                actions.append(.init("Cancel", style: .muted))
                self.presentPrimeSheet(
                    title: program.title,
                    message: "Airs \(f.string(from: program.start)) on \(ChannelNames.clean(stream.name))",
                    actions: actions)
                return
            }
            if program.isOnNow {
                self.playLive(stream)
            } else if stream.hasArchive {
                guard let url = XtreamAPI.shared.timeshiftURL(
                    streamId: stream.streamId, start: program.start,
                    durationMinutes: program.durationMinutes) else { return }
                let player = LiveTVPlayerViewController(vod: .init(
                    url: url, itemId: nil, title: program.title,
                    startPositionTicks: 0, item: nil, nextEpisode: nil, onPlayNext: nil))
                (self.parent as? RootViewController)?.present(player, animated: true)
            } else {
                self.playLive(stream)
            }
        }

        // Embed the search container as a child VC
        addChild(searchContainerVC)
        view.addSubview(searchContainerVC.view)
        searchContainerVC.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchContainerVC.view.topAnchor.constraint(equalTo: view.topAnchor),
            searchContainerVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            searchContainerVC.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            searchContainerVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        searchContainerVC.didMove(toParent: self)
    }

    /// Called by RootViewController when sidebar opens — hide search UI entirely
    func dismissSearch() {
        searchController.searchBar.resignFirstResponder()
        view.endEditing(true)
        searchContainerVC.view.alpha = 0
    }

    /// Called when focus returns to content — show search UI again
    func showSearch() {
        searchContainerVC.view.alpha = 1
    }

    /// Tune a channel from search — same auto-best resolution as the page.
    private func playLive(_ stream: XtreamStream) {
        let resolved = ChannelFeedPreference.resolve(stream, catalog: XtreamAPI.shared.cachedCatalog())
        RecentChannels.record(stream)
        EPGStore.shared.register(streams: [resolved])
        let player = LiveTVPlayerViewController(
            stream: resolved, channels: [stream],
            cleanName: { ChannelNames.clean($0.name) })
        (parent as? RootViewController)?.present(player, animated: true)
    }

    /// The live lineup search matches against. Prefers the full (pre-dedupe)
    /// mirror so every feed variant of a channel is findable — searching
    /// "paramount" should surface all its feeds, not the single deduped one
    /// the shelves show. Falls back to the section mirror if the full one
    /// hasn't been written yet (first run after update, before Live TV loads).
    private static func lineupStreams() -> [XtreamStream] {
        var seen = Set<Int>()
        if let data = UserDefaults.standard.data(forKey: "livetv.fullCatalogMirror"),
           let full = try? JSONDecoder().decode([XtreamStream].self, from: data),
           !full.isEmpty {
            return full.filter { seen.insert($0.streamId).inserted }
        }

        struct Cache: Codable {
            struct Section: Codable { let name: String; let streams: [XtreamStream] }
            let sections: [Section]
            let savedAt: Date
        }
        guard let data = UserDefaults.standard.data(forKey: "livetv.catalogMirror"),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return [] }
        return cache.sections.flatMap(\.streams).filter { seen.insert($0.streamId).inserted }
    }
}

extension SearchViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text ?? ""
        searchTask?.cancel()
        resultsController.query = query

        guard query.count >= 2 else {
            resultsController.results = []
            resultsController.channels = []
            resultsController.programs = []
            resultsController.recordings = []
            resultsController.refreshEmptyState()
            resultsController.collectionView.reloadData()
            return
        }

        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }

            // Live results are local and instant.
            let lineup = Self.lineupStreams()
            let q = query.lowercased()
            // Match the raw provider name too, not just the cleaned display
            // name: clean() strips prefixes/quality tags, so matching only it
            // hides feeds whose searchable text lives in the stripped part.
            let channelHits = lineup.filter {
                $0.name.lowercased().contains(q)
                    || ChannelNames.clean($0.name).lowercased().contains(q)
            }.prefix(40)
            let byId = Dictionary(uniqueKeysWithValues: lineup.map { ($0.streamId, $0) })
            let programHits = EPGStore.shared.searchPrograms(query: query)
                .compactMap { hit -> (stream: XtreamStream, program: LiveProgram)? in
                    guard let stream = byId[hit.streamId] else { return nil }
                    return (stream, hit.program)
                }.prefix(18)
            resultsController.channels = Array(channelHits)
            resultsController.programs = Array(programHits)
            resultsController.recordings = DVRStore.all().filter {
                $0.title.lowercased().contains(q) || $0.channelName.lowercased().contains(q)
            }
            resultsController.refreshEmptyState()
            resultsController.collectionView.reloadData()

            do {
                let response = try await JellyfinAPI.shared.getItems(
                    includeItemTypes: "Movie,Series",
                    limit: 30,
                    searchTerm: query
                )
                if !Task.isCancelled {
                    resultsController.results = response.items
                    resultsController.refreshEmptyState()
                    resultsController.collectionView.reloadData()
                    resultsController.focusResults()
                }
            } catch {
                guard !Task.isCancelled else { return }
                Log.error(.jellyfin, "Search failed: \(error)")
                resultsController.results = []
                resultsController.refreshEmptyState()
                resultsController.collectionView.reloadData()
            }
        }
    }
}

// MARK: - Results Controller

