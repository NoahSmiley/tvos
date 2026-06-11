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
        resultsController.onSelectProgram = { [weak self] stream, program in
            guard let self else { return }
            if !program.isPast, !program.isOnNow {
                // Future: offer to record it.
                let f = XtreamAPI.epgDisplayFormatter
                let alert = UIAlertController(
                    title: program.title,
                    message: "Airs \(f.string(from: program.start)) on \(ChannelNames.clean(stream.name))",
                    preferredStyle: .actionSheet)
                if stream.hasArchive {
                    let recorded = DVRStore.isRecorded(streamId: stream.streamId, start: program.start)
                    alert.addAction(UIAlertAction(title: recorded ? "Recorded" : "Record", style: .default) { _ in
                        if !recorded { DVRStore.add(stream: stream, program: program) }
                    })
                }
                alert.addAction(UIAlertAction(title: "Watch Channel Live", style: .default) { [weak self] _ in
                    self?.playLive(stream)
                })
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
                self.present(alert, animated: true)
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

    /// The curated live lineup, from the same purge-proof snapshot the Live
    /// TV page boots from.
    private static func lineupStreams() -> [XtreamStream] {
        struct Cache: Codable {
            struct Section: Codable { let name: String; let streams: [XtreamStream] }
            let sections: [Section]
            let savedAt: Date
        }
        guard let data = UserDefaults.standard.data(forKey: "livetv.catalogMirror"),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return [] }
        var seen = Set<Int>()
        return cache.sections.flatMap(\.streams).filter { seen.insert($0.streamId).inserted }
    }
}

extension SearchViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text ?? ""
        searchTask?.cancel()

        guard query.count >= 2 else {
            resultsController.results = []
            resultsController.channels = []
            resultsController.programs = []
            resultsController.collectionView.reloadData()
            return
        }

        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }

            // Live results are local and instant.
            let lineup = Self.lineupStreams()
            let q = query.lowercased()
            let channelHits = lineup.filter {
                ChannelNames.clean($0.name).lowercased().contains(q)
            }.prefix(12)
            let byId = Dictionary(uniqueKeysWithValues: lineup.map { ($0.streamId, $0) })
            let programHits = EPGStore.shared.searchPrograms(query: query)
                .compactMap { hit -> (stream: XtreamStream, program: LiveProgram)? in
                    guard let stream = byId[hit.streamId] else { return nil }
                    return (stream, hit.program)
                }.prefix(18)
            resultsController.channels = Array(channelHits)
            resultsController.programs = Array(programHits)
            resultsController.collectionView.reloadData()

            do {
                let response = try await JellyfinAPI.shared.getItems(
                    includeItemTypes: "Movie,Series",
                    limit: 30,
                    searchTerm: query
                )
                if !Task.isCancelled {
                    resultsController.results = response.items
                    resultsController.collectionView.reloadData()
                    resultsController.focusResults()
                }
            } catch {
                guard !Task.isCancelled else { return }
                Log.error(.jellyfin, "Search failed: \(error)")
                resultsController.results = []
                resultsController.collectionView.reloadData()
            }
        }
    }
}

// MARK: - Results Controller

