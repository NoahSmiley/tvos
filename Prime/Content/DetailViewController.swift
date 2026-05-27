import UIKit

final class DetailViewController: UIViewController {

    private var item: JellyfinItem

    private let backdropImageView = UIImageView()
    private let bottomGradient = CAGradientLayer()
    private let leftGradient = CAGradientLayer()

    private let scrollView = UIScrollView()
    private let solidBackground = UIView()
    private let contentStack = UIStackView()

    private let logoImageView = UIImageView()
    private let titleLabel = UILabel()
    private let playButton = FocusableButton()
    private let listButton = FocusableButton()

    private var seasons: [JellyfinItem] = []
    private var selectedSeasonId: String?
    private var episodes: [JellyfinItem] = []

    /// For series only — the episode that the Play button will resolve to
    /// (resume, or next unwatched, or S01E01). Drives the button label.
    private var nextUpEpisode: JellyfinItem?
    private var seasonPillButtons: [SeasonPillButton] = []
    private var seasonPickerScroll: UIScrollView?
    private var episodesWrapper: UIView?
    private var episodesStack: UIStackView?

    private var castCollectionView: UICollectionView?
    private var castMembers: [(name: String, role: String?, id: String)] = []

    private let horizontalPad: CGFloat = 80

    init(item: JellyfinItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.background
        observeBackgroundTheme { [weak self] color in
            self?.view.backgroundColor = color
            self?.solidBackground.backgroundColor = color
        }
        setupBackdrop()
        setupScrollView()
        buildContent()
        loadData()

        NotificationCenter.default.addObserver(
            forName: .playbackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.refreshAfterPlayback() }
    }

    /// Re-fetch the current item's userData (and reload the current season for
    /// series) so resume positions and the Play/Resume label stay accurate
    /// after the user returns from playback.
    private func refreshAfterPlayback() {
        Task {
            do {
                let fresh = try await JellyfinAPI.shared.getItem(id: item.id)
                item = fresh

                if item.type == "Series" {
                    await refreshNextUpEpisode()
                    if let seasonId = selectedSeasonId {
                        episodes = try await JellyfinAPI.shared.getEpisodes(
                            seriesId: item.id, seasonId: seasonId
                        )
                        rebuildEpisodeRows()
                    }
                } else {
                    updatePlayButtonTitle()
                }
            } catch {
                print("[Detail] refreshAfterPlayback: \(error)")
            }
        }
    }

    /// Cache the series' next-up episode so we can label the Play button
    /// with the episode the user will actually land on.
    private func refreshNextUpEpisode() async {
        do {
            let next = try await JellyfinAPI.shared.getNextUp(seriesId: item.id)
            nextUpEpisode = next
            if let next {
                print("[Detail] NextUp(\(item.id)) → \(Self.episodeShortLabel(next)) id=\(next.id) ticks=\((next.userData?.playbackPositionTicks ?? 0) / 10_000_000)s")
            } else {
                print("[Detail] NextUp(\(item.id)) → nil")
            }
            updatePlayButtonTitle()
        } catch {
            print("[Detail] refreshNextUpEpisode: \(error)")
        }
    }

    private func updatePlayButtonTitle() {
        let title: String
        if item.type == "Series", let next = nextUpEpisode {
            let label = Self.episodeShortLabel(next)
            let action = (next.userData?.playbackPositionTicks ?? 0) > 0 ? "Resume" : "Play"
            title = "\(action) \(label)"
        } else if (item.userData?.playbackPositionTicks ?? 0) > 0 {
            title = "Resume"
        } else {
            title = "Play"
        }
        playButton.style(title: title, icon: "play.fill", isPrimary: true)
    }

    /// Formats an episode as "S2:E5" for the Play button.
    private static func episodeShortLabel(_ episode: JellyfinItem) -> String {
        let s = episode.parentIndexNumber ?? 0
        let e = episode.indexNumber ?? 0
        return "S\(s):E\(e)"
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = backdropImageView.bounds
        bottomGradient.frame = b
        leftGradient.frame = CGRect(x: 0, y: 0, width: b.width * 0.45, height: b.height)
    }

    // MARK: - Backdrop (fixed)

    private func setupBackdrop() {
        backdropImageView.contentMode = .scaleAspectFill
        backdropImageView.clipsToBounds = true
        backdropImageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropImageView)

        NSLayoutConstraint.activate([
            backdropImageView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropImageView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.75)
        ])

        let bg = AppTheme.background.cgColor
        let clear = UIColor.clear.cgColor

        bottomGradient.colors = [clear, UIColor(white: 0.04, alpha: 0.2).cgColor, bg]
        bottomGradient.locations = [0.0, 0.7, 1.0]
        backdropImageView.layer.addSublayer(bottomGradient)

        leftGradient.colors = [UIColor.black.withAlphaComponent(0.15).cgColor, clear]
        leftGradient.startPoint = CGPoint(x: 0, y: 0.5)
        leftGradient.endPoint = CGPoint(x: 0.1, y: 0.5)
        backdropImageView.layer.addSublayer(leftGradient)

        let backdropId = item.seriesId ?? item.id
        let url = JellyfinAPI.shared.imageURL(itemId: backdropId, imageType: "Backdrop", maxWidth: 1920)
            ?? JellyfinAPI.shared.imageURL(itemId: item.id, imageType: "Backdrop", maxWidth: 1920)
        Task {
            backdropImageView.image = await ImageLoader.shared.loadImage(from: url)
        }
    }

    // MARK: - Scroll View

    private func setupScrollView() {
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // Solid background that covers everything below the hero area
        solidBackground.backgroundColor = AppTheme.background
        solidBackground.clipsToBounds = false
        solidBackground.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(solidBackground)

        // Vignette gradient at top of solid background (fades from transparent to bgColor)
        let topVignette = CAGradientLayer()
        topVignette.colors = [UIColor.clear.cgColor, AppTheme.background.cgColor]
        topVignette.locations = [0.0, 1.0]
        topVignette.frame = CGRect(x: 0, y: -120, width: 3000, height: 120)
        solidBackground.layer.addSublayer(topVignette)

        contentStack.axis = .vertical
        contentStack.spacing = 36
        contentStack.alignment = .leading
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: horizontalPad),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -horizontalPad),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -200),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -(horizontalPad * 2)),

            // Solid bg starts where the backdrop gradient ends and extends to the bottom
            solidBackground.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 700),
            solidBackground.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor),
            solidBackground.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor),
            solidBackground.bottomAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: 200)
        ])
    }

    // MARK: - Content

    private func buildContent() {
        // Spacer to push content below backdrop
        let spacer = UIView()
        spacer.heightAnchor.constraint(equalToConstant: 450).isActive = true
        contentStack.addArrangedSubview(spacer)

        // Logo or title — scaleAspectFit but constrained so no empty space
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.clipsToBounds = true
        logoImageView.isHidden = true
        NSLayoutConstraint.activate([
            logoImageView.heightAnchor.constraint(equalToConstant: 120)
        ])
        contentStack.addArrangedSubview(logoImageView)

        titleLabel.text = item.seriesName ?? item.name
        titleLabel.font = AppTheme.font(50, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowRadius = 4
        titleLabel.layer.shadowOpacity = 0.7
        titleLabel.layer.shadowOffset = .zero
        contentStack.addArrangedSubview(titleLabel)

        // Meta row — compact
        let metaStack = UIStackView()
        metaStack.axis = .horizontal
        metaStack.spacing = 14
        metaStack.alignment = .center

        if let year = item.productionYear { addMeta(to: metaStack, text: "\(year)") }
        if let rating = item.officialRating { addMeta(to: metaStack, text: rating) }
        if let mins = item.runtimeMinutes { addMeta(to: metaStack, text: "\(mins) min") }
        if let score = item.communityRating {
            let s = UIStackView()
            s.axis = .horizontal; s.spacing = 4; s.alignment = .center
            let star = UIImageView(image: UIImage(systemName: "star.fill"))
            star.tintColor = AppTheme.ratingGold
            star.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16)
            s.addArrangedSubview(star)
            let l = UILabel()
            l.text = String(format: "%.1f", score)
            l.font = AppTheme.font(21, weight: .semibold)
            l.textColor = .white
            s.addArrangedSubview(l)
            metaStack.addArrangedSubview(s)
        }
        if let genres = item.genres?.prefix(3), !genres.isEmpty {
            addMeta(to: metaStack, text: genres.joined(separator: " · "))
        }

        contentStack.addArrangedSubview(metaStack)

        // Buttons — smaller
        let buttonStack = UIStackView()
        buttonStack.axis = .horizontal
        buttonStack.spacing = 14

        updatePlayButtonTitle()
        playButton.addTarget(self, action: #selector(playTapped), for: .primaryActionTriggered)
        buttonStack.addArrangedSubview(playButton)

        listButton.style(title: "My List", icon: "plus", isPrimary: false)
        buttonStack.addArrangedSubview(listButton)

        contentStack.addArrangedSubview(buttonStack)

        // Synopsis — 3 lines max, cleaner
        if let overview = item.overview, !overview.isEmpty {
            let synopsisLabel = UILabel()
            synopsisLabel.text = overview
            synopsisLabel.font = AppTheme.font(24)
            synopsisLabel.textColor = UIColor(white: 0.6, alpha: 1)
            synopsisLabel.numberOfLines = 4

            let wrapper = UIView()
            wrapper.addSubview(synopsisLabel)
            synopsisLabel.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                synopsisLabel.topAnchor.constraint(equalTo: wrapper.topAnchor),
                synopsisLabel.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
                synopsisLabel.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
                synopsisLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 800)
            ])
            contentStack.addArrangedSubview(wrapper)
        }

        // Prepare cast data
        if let people = item.people {
            castMembers = people.filter { $0.type == "Actor" }.prefix(15).map { ($0.name, $0.role, $0.id) }
        }
        if castMembers.isEmpty, let people = item.people {
            castMembers = people.prefix(15).map { ($0.name, $0.role, $0.id) }
        }

        // For movies, add cast now. For series, cast goes after seasons/episodes (added in loadData).
        if item.type != "Series" && !castMembers.isEmpty {
            setupCastSection()
        }

        // Load logo
        let logoId = item.seriesId ?? item.id
        let logoURL = JellyfinAPI.shared.imageURL(itemId: logoId, imageType: "Logo", maxWidth: 800)
        Task {
            let logo = await ImageLoader.shared.loadImage(from: logoURL)
            if let logo {
                logoImageView.image = logo
                logoImageView.isHidden = false
                titleLabel.isHidden = true

                // Set width based on actual aspect ratio so view fits tightly (no centering gap)
                let aspect = logo.size.width / logo.size.height
                let targetWidth = min(120 * aspect, 450)
                logoImageView.widthAnchor.constraint(equalToConstant: targetWidth).isActive = true
            }
        }
    }

    private func addMeta(to stack: UIStackView, text: String) {
        let l = UILabel()
        l.text = text
        l.font = AppTheme.font(21, weight: .medium)
        l.textColor = UIColor(white: 0.55, alpha: 1)
        stack.addArrangedSubview(l)
    }

    // MARK: - Cast (focusable cells so scrolling works)

    private func setupCastSection() {
        let wrapper = UIView()

        let title = UILabel()
        title.text = "Cast & Crew"
        title.font = AppTheme.font(28, weight: .semibold)
        title.textColor = .white
        title.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(title)

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 120, height: 160)
        layout.minimumInteritemSpacing = 20
        layout.minimumLineSpacing = 20

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.clipsToBounds = false
        cv.register(CastCell.self, forCellWithReuseIdentifier: "CastCell")
        cv.dataSource = self
        cv.delegate = self
        cv.tag = 999
        cv.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(cv)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: wrapper.topAnchor),
            title.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            cv.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 16),
            cv.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            cv.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            cv.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            cv.heightAnchor.constraint(equalToConstant: 180)
        ])

        castCollectionView = cv

        // Force full width
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    // MARK: - Data

    private func loadData() {
        if item.type == "Series" {
            // Show skeleton episodes while loading
            showEpisodeSkeletons()

            // Resolve the Play button label (e.g. "Resume S2:E5") in parallel
            // with the seasons fetch.
            Task { await refreshNextUpEpisode() }

            Task {
                do {
                    seasons = try await JellyfinAPI.shared.getSeasons(seriesId: item.id)
                    removeEpisodeSkeletons()
                    if !seasons.isEmpty {
                        setupSeasonPicker()
                        setupEpisodesSection()
                        selectSeason(seasons[0])
                    }
                    // Add cast after seasons/episodes for Series
                    if !castMembers.isEmpty {
                        setupCastSection()
                    }
                } catch {
                    removeEpisodeSkeletons()
                }
            }
        }
    }

    private var episodeSkeletonViews: [UIView] = []

    private func showEpisodeSkeletons() {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let titleShimmer = ShimmerView.textSkeleton(width: 180, height: 26)
        wrapper.addSubview(titleShimmer)
        titleShimmer.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(stack)

        for _ in 0..<4 {
            let row = SkeletonEpisodeRowView()
            stack.addArrangedSubview(row)
        }

        NSLayoutConstraint.activate([
            titleShimmer.topAnchor.constraint(equalTo: wrapper.topAnchor),
            titleShimmer.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            stack.topAnchor.constraint(equalTo: titleShimmer.bottomAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])

        contentStack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        episodeSkeletonViews.append(wrapper)
    }

    private func removeEpisodeSkeletons() {
        UIView.animate(withDuration: 0.3) {
            for v in self.episodeSkeletonViews { v.alpha = 0 }
        } completion: { _ in
            for v in self.episodeSkeletonViews { v.removeFromSuperview() }
            self.episodeSkeletonViews.removeAll()
        }
    }

    // MARK: - Season Picker (capsule pills)

    private func setupSeasonPicker() {
        let wrapper = UIView()

        let label = UILabel()
        label.text = "Seasons"
        label.font = AppTheme.font(28, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.clipsToBounds = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(scroll)
        seasonPickerScroll = scroll

        let pillStack = UIStackView()
        pillStack.axis = .horizontal
        pillStack.spacing = 12
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(pillStack)

        for season in seasons {
            let pill = SeasonPillButton(season: season)
            pill.addTarget(self, action: #selector(seasonPillTapped(_:)), for: .primaryActionTriggered)
            pillStack.addArrangedSubview(pill)
            seasonPillButtons.append(pill)
        }

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 60),
            pillStack.topAnchor.constraint(equalTo: scroll.topAnchor),
            pillStack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            pillStack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            pillStack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            pillStack.heightAnchor.constraint(equalTo: scroll.heightAnchor)
        ])

        wrapper.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    @objc private func seasonPillTapped(_ sender: SeasonPillButton) {
        guard let season = sender.season else { return }
        selectSeason(season)
    }

    private func selectSeason(_ season: JellyfinItem) {
        selectedSeasonId = season.id
        for pill in seasonPillButtons {
            pill.setSelectedState(pill.season?.id == season.id)
        }

        Task {
            do {
                episodes = try await JellyfinAPI.shared.getEpisodes(seriesId: item.id, seasonId: season.id)
                rebuildEpisodeRows()
            } catch {
                print("[Detail] Season \(season.id) episodes: \(error)")
                episodes = []
                rebuildEpisodeRows()
            }
        }
    }

    // MARK: - Episodes Section

    private func setupEpisodesSection() {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = "Episodes"
        label.font = AppTheme.font(28, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(stack)
        episodesStack = stack

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrapper.topAnchor),
            label.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            stack.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])

        episodesWrapper = wrapper
        contentStack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func rebuildEpisodeRows() {
        guard let stack = episodesStack else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        for (index, episode) in episodes.enumerated() {
            let row = EpisodeRowView(episode: episode)
            row.onSelect = { [weak self] ep in
                self?.playEpisode(ep)
            }
            stack.addArrangedSubview(row)

            if index < episodes.count - 1 {
                let divider = UIView()
                divider.backgroundColor = UIColor.white.withAlphaComponent(0.08)
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(divider)
            }
        }
    }

    private func playEpisode(_ episode: JellyfinItem) {
        guard let url = JellyfinAPI.shared.playbackURL(itemId: episode.id) else { return }
        let startTicks = episode.userData?.playbackPositionTicks ?? 0
        let displayTitle = "S\(episode.parentIndexNumber ?? 0)E\(episode.indexNumber ?? 0) - \(episode.name)"
        print("[Detail] Play \(displayTitle) (id=\(episode.id)) startTicks=\(startTicks / 10_000_000)s")
        let playerVC = PlayerViewController(streamURL: url, itemId: episode.id, title: displayTitle, startPositionTicks: startTicks)
        playerVC.configureChapters(from: episode)

        // Find next episode
        if let idx = episodes.firstIndex(where: { $0.id == episode.id }), idx + 1 < episodes.count {
            let next = episodes[idx + 1]
            playerVC.setNextEpisode(next)
            playerVC.onPlayNextEpisode = { [weak self] nextEp in
                self?.playEpisode(nextEp)
            }
        }

        present(playerVC, animated: true)
    }

    // MARK: - Actions

    @objc private func playTapped() {
        if item.type == "Series" {
            playSeriesFromBestEpisode()
            return
        }
        guard let url = JellyfinAPI.shared.playbackURL(itemId: item.id) else { return }
        let playerVC = PlayerViewController(
            streamURL: url, itemId: item.id,
            title: item.seriesName ?? item.name,
            startPositionTicks: item.userData?.playbackPositionTicks ?? 0
        )
        playerVC.configureChapters(from: item)
        present(playerVC, animated: true)
    }

    /// Resolve "which episode plays when the user hits Play on a series" via
    /// Jellyfin's NextUp endpoint (resume episode → next unwatched), falling
    /// back to S01E01 if NextUp is empty, then hand off to `playEpisode`.
    ///
    /// Always re-resolves at tap time (does NOT use the cached label state) so
    /// the action and label can never silently diverge. Re-fetches the chosen
    /// episode by ID right before playing so resume ticks are server-fresh.
    /// Logs every decision for diagnosis.
    private func playSeriesFromBestEpisode() {
        let seriesId = item.id
        playButton.isEnabled = false
        Task { [weak self] in
            guard let self else { return }
            defer { self.playButton.isEnabled = true }
            do {
                print("[Detail] Tap Play on series id=\(seriesId)")
                var chosen = try await JellyfinAPI.shared.getNextUp(seriesId: seriesId)
                if let chosen {
                    print("[Detail] Tap NextUp → \(Self.episodeShortLabel(chosen)) id=\(chosen.id)")
                } else {
                    print("[Detail] Tap NextUp → nil, falling back to first episode")
                    chosen = try await JellyfinAPI.shared.getFirstEpisode(seriesId: seriesId)
                    if let chosen {
                        print("[Detail] Tap FirstEpisode → \(Self.episodeShortLabel(chosen)) id=\(chosen.id)")
                    } else {
                        print("[Detail] Tap FirstEpisode → nil")
                    }
                }

                guard let episode = chosen else {
                    print("[Detail] No playable episode found for series \(seriesId)")
                    return
                }

                // Re-fetch the episode by ID so resume ticks reflect the server's
                // truth right now, not whatever was cached when NextUp ran.
                let fresh = (try? await JellyfinAPI.shared.getItem(id: episode.id)) ?? episode
                print("[Detail] Tap-resolved play target: \(Self.episodeShortLabel(fresh)) id=\(fresh.id) freshTicks=\((fresh.userData?.playbackPositionTicks ?? 0) / 10_000_000)s")
                self.playEpisode(fresh)
            } catch {
                print("[Detail] playSeriesFromBestEpisode: \(error)")
            }
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        return [playButton]
    }

}

// MARK: - Collection View (Cast only)

extension DetailViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return castMembers.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "CastCell", for: indexPath) as! CastCell
        let member = castMembers[indexPath.item]
        cell.configure(name: member.name, role: member.role, personId: member.id)
        return cell
    }
}

// MARK: - Cast Cell (focusable)

