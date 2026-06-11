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
    private let restartButton = FocusableButton()
    private let listButton = FocusableButton()
    private let moreButton = FocusableButton()

    private var seasons: [JellyfinItem] = []
    private var selectedSeasonId: String?
    private var episodes: [JellyfinItem] = []

    /// For series only — the episode that the Play button will resolve to
    /// (resume, or next unwatched, or S01E01). Drives the button label.
    private var nextUpEpisode: JellyfinItem?
    private var seasonPillButtons: [SeasonPillButton] = []
    private var episodesStack: UIStackView?

    private var castMembers: [(name: String, role: String?, id: String)] = []

    private let horizontalPad: CGFloat = Layout.screenPadding

    /// All in-flight async work, cancelled on dealloc so a dismissed detail
    /// page doesn't keep running network calls (and holding self) after the
    /// user has navigated away. Keyed so each task removes its own handle on
    /// completion (completed tasks aren't "cancelled" — pruning by
    /// isCancelled never shrank this).
    private var tasks: [UUID: Task<Void, Never>] = [:]

    /// Token for the .playbackStateChanged subscription so we can remove it.
    private var playbackObserver: NSObjectProtocol?

    init(item: JellyfinItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        tasks.values.forEach { $0.cancel() }
        if let playbackObserver {
            NotificationCenter.default.removeObserver(playbackObserver)
        }
    }

    /// Tracks a task for cancellation on dealloc; the task removes its own
    /// handle when it finishes.
    private func track(_ task: Task<Void, Never>) {
        let id = UUID()
        tasks[id] = task
        Task { [weak self] in
            _ = await task.value
            self?.tasks.removeValue(forKey: id)
        }
    }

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

        playbackObserver = NotificationCenter.default.addObserver(
            forName: .playbackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // Every kept-alive detail page hears this notification; only the
            // visible one refetches now. Hidden pages mark themselves stale
            // and catch up when (if) they're shown again.
            if self.viewIfLoaded?.window != nil && self.view.isHidden == false {
                self.refreshAfterPlayback()
            } else {
                self.needsPlaybackRefresh = true
            }
        }
    }

    /// Set when playback finished while this page was hidden in the nav
    /// stack; consumed on next appearance.
    private var needsPlaybackRefresh = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if needsPlaybackRefresh {
            needsPlaybackRefresh = false
            refreshAfterPlayback()
        }
    }

    /// Re-fetch the current item's userData (and reload the current season for
    /// series) so resume positions and the Play/Resume label stay accurate
    /// after the user returns from playback.
    private func refreshAfterPlayback() {
        track(Task { [weak self] in
            guard let self else { return }
            do {
                let fresh = try await JellyfinAPI.shared.getItem(id: self.item.id)
                if Task.isCancelled { return }
                self.item = fresh
                self.isFavorite = fresh.userData?.isFavorite ?? false
                self.updateListButton()

                if self.item.type == "Series" {
                    await self.refreshNextUpEpisode()
                    if let seasonId = self.selectedSeasonId {
                        let eps = try await JellyfinAPI.shared.getEpisodes(
                            seriesId: self.item.id, seasonId: seasonId
                        )
                        if Task.isCancelled { return }
                        self.episodes = eps
                        self.rebuildEpisodeRows()
                    }
                } else {
                    self.updatePlayButtonTitle()
                }
            } catch {
                Log.error(.detail, "refreshAfterPlayback: \(error)")
            }
        })
    }

    /// Cache the series' next-up episode so we can label the Play button
    /// with the episode the user will actually land on.
    private func refreshNextUpEpisode() async {
        do {
            let next = try await JellyfinAPI.shared.getNextUp(seriesId: item.id)
            if Task.isCancelled { return }
            nextUpEpisode = next
            if let next {
                Log.debug(.detail, "NextUp → \(Self.episodeShortLabel(next)) ticks=\((next.userData?.playbackPositionTicks ?? 0) / 10_000_000)s")
            } else {
                Log.debug(.detail, "NextUp → nil")
            }
            updatePlayButtonTitle()
        } catch {
            Log.error(.detail, "refreshNextUpEpisode: \(error)")
        }
    }

    private func updatePlayButtonTitle() {
        let title: String
        var hasProgress = false
        if item.type == "Series", let next = nextUpEpisode {
            let label = Self.episodeShortLabel(next)
            hasProgress = (next.userData?.playbackPositionTicks ?? 0) > 0
            title = "\(hasProgress ? "Resume" : "Play") \(label)"
        } else if (item.userData?.playbackPositionTicks ?? 0) > 0 {
            hasProgress = true
            title = "Resume"
        } else {
            title = "Play"
        }
        playButton.style(title: title, icon: "play.fill", isPrimary: true)
        restartButton.isHidden = !hasProgress
    }

    /// Formats an episode as "S2:E5" for the Play button.
    private static func episodeShortLabel(_ episode: JellyfinItem) -> String {
        let s = episode.parentIndexNumber ?? 0
        let e = episode.indexNumber ?? 0
        return "S\(s):E\(e)"
    }

    /// Editorial column views that rise in on first appearance. The action
    /// buttons are excluded — they're the initial focus target and must never
    /// pass through an unfocusable alpha-0 frame.
    private var editorialCascadeViews: [UIView] = []
    private var didAnimateIn = false

    /// Shows logo OR text title — whichever the fetch resolved to. If the
    /// entrance cascade has already revealed the (empty) title zone, the
    /// representation fades in on its own; otherwise the cascade carries it.
    private func revealTitleRepresentation(_ view: UIView) {
        view.isHidden = false
        guard didAnimateIn else { return }
        view.alpha = 0
        UIView.animate(withDuration: 0.35, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction]) {
            view.alpha = 1
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didAnimateIn else { return }
        didAnimateIn = true
        Motion.cascade(editorialCascadeViews, distance: 12, stagger: 0.05, delay: 0.05)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = backdropImageView.bounds
        bottomGradient.frame = b
        leftGradient.frame = CGRect(x: 0, y: 0, width: b.width * 0.45, height: b.height)
    }

    /// Subtle, infinite Ken-Burns drift on the hero backdrop. Slow scale + pan
    /// reads as "alive" the way premium streaming detail pages do, without
    /// distracting from the content.
    private func startBackdropKenBurns() {
        backdropImageView.transform = .identity
        UIView.animate(
            withDuration: 20,
            delay: 0,
            options: [.autoreverse, .repeat, .curveEaseInOut, .allowUserInteraction]
        ) {
            self.backdropImageView.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
                .translatedBy(x: -12, y: -8)
        }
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
            backdropImageView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.82)
        ])

        let bg = AppTheme.background.cgColor
        let clear = UIColor.clear.cgColor

        bottomGradient.colors = [clear, UIColor(white: 0.03, alpha: 0.3).cgColor, bg]
        bottomGradient.locations = [0.0, 0.66, 1.0]
        backdropImageView.layer.addSublayer(bottomGradient)

        // Soft leading darkening so title/buttons always read over bright art.
        leftGradient.colors = [UIColor.black.withAlphaComponent(0.45).cgColor, clear]
        leftGradient.startPoint = CGPoint(x: 0, y: 0.5)
        leftGradient.endPoint = CGPoint(x: 1.0, y: 0.5)
        backdropImageView.layer.addSublayer(leftGradient)

        let backdropId = item.seriesId ?? item.id
        let url = JellyfinAPI.shared.imageURL(itemId: backdropId, imageType: "Backdrop", maxWidth: 2560)
            ?? JellyfinAPI.shared.imageURL(itemId: item.id, imageType: "Backdrop", maxWidth: 2560)
        track(Task { [weak self] in
            let image = await ImageLoader.shared.loadImage(from: url)
            guard let self, !Task.isCancelled else { return }
            // Fade the backdrop up — a full-screen image popping in is the
            // single most visible flash on the page.
            self.backdropImageView.alpha = 0
            self.backdropImageView.image = image
            UIView.animate(withDuration: 0.6, delay: 0,
                           options: [.curveEaseOut, .allowUserInteraction]) {
                self.backdropImageView.alpha = 1
            }
            self.startBackdropKenBurns()
        })
    }

    // MARK: - Scroll View

    private func setupScrollView() {
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsVerticalScrollIndicator = false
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
        spacer.heightAnchor.constraint(equalToConstant: 460).isActive = true
        contentStack.addArrangedSubview(spacer)

        // Logo / title share a fixed-height zone. The logo arrives async and
        // used to *replace* the text title in the stack — a different-height
        // view swapping in reflowed everything below it mid-entrance. The
        // zone's height never changes; the swap is invisible to layout.
        let titleZone = UIView()
        titleZone.translatesAutoresizingMaskIntoConstraints = false

        logoImageView.contentMode = .scaleAspectFit
        logoImageView.clipsToBounds = true
        logoImageView.isHidden = true
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        titleZone.addSubview(logoImageView)

        titleLabel.text = item.seriesName ?? item.name
        titleLabel.font = AppTheme.font(64, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowRadius = 10
        titleLabel.layer.shadowOpacity = 0.6
        titleLabel.layer.shadowOffset = CGSize(width: 0, height: 3)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        // Hidden until the logo fetch resolves: showing the text title and
        // then swapping it for the logo artwork reads as a flash. The zone
        // reveals whichever representation wins, exactly once.
        titleLabel.isHidden = true
        titleZone.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            titleZone.heightAnchor.constraint(equalToConstant: 150),

            logoImageView.leadingAnchor.constraint(equalTo: titleZone.leadingAnchor),
            logoImageView.bottomAnchor.constraint(equalTo: titleZone.bottomAnchor),
            logoImageView.heightAnchor.constraint(lessThanOrEqualToConstant: 150),

            titleLabel.leadingAnchor.constraint(equalTo: titleZone.leadingAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: titleZone.bottomAnchor, constant: -6),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: titleZone.trailingAnchor)
        ])

        contentStack.addArrangedSubview(titleZone)
        titleZone.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        editorialCascadeViews = [titleZone]

        // Meta row — text facts stay quiet; certifications sit in hairline
        // chips the way HBO badges them.
        let metaStack = UIStackView()
        metaStack.axis = .horizontal
        metaStack.spacing = 16
        metaStack.alignment = .center

        if let year = item.productionYear { addMeta(to: metaStack, text: "\(year)") }
        if let rating = item.officialRating { metaStack.addArrangedSubview(Self.metaChip(rating)) }
        if let badge = item.qualityBadge { metaStack.addArrangedSubview(Self.metaChip(badge)) }
        if let range = item.dynamicRangeBadge { metaStack.addArrangedSubview(Self.metaChip(range.uppercased())) }
        if let mins = item.runtimeMinutes, mins > 0 { addMeta(to: metaStack, text: "\(mins) min") }
        if let score = item.communityRating {
            let s = UIStackView()
            s.axis = .horizontal; s.spacing = 5; s.alignment = .center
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
        if FavoritePicks.isFavorite(item) {
            // Sits inline with the rating, crown + name in the brand accent.
            let s = UIStackView()
            s.axis = .horizontal; s.spacing = 6; s.alignment = .center
            let crown = UIImageView(image: UIImage(systemName: "crown.fill"))
            crown.tintColor = AppTheme.accent
            crown.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            s.addArrangedSubview(crown)
            let l = UILabel()
            l.text = FavoritePicks.label
            l.font = AppTheme.font(21, weight: .semibold)
            l.textColor = AppTheme.accent
            s.addArrangedSubview(l)
            metaStack.addArrangedSubview(s)
        }

        contentStack.addArrangedSubview(metaStack)
        editorialCascadeViews.append(metaStack)

        // Tech specs — the server's ffprobe analysis of the actual file
        // (codec, bit depth, dynamic range, bitrate, audio). Quiet small
        // type; the player's Quality panel verifies these live.
        if let specs = item.techSpecLine {
            let specLabel = UILabel()
            specLabel.attributedText = NSAttributedString(string: specs.uppercased(), attributes: [
                .font: AppTheme.font(16, weight: .semibold),
                .foregroundColor: UIColor(white: 0.42, alpha: 1),
                .kern: 1.4
            ])
            specLabel.numberOfLines = 1
            contentStack.addArrangedSubview(specLabel)
            contentStack.setCustomSpacing(14, after: metaStack)
            editorialCascadeViews.append(specLabel)
        }

        // Actions
        let buttonStack = UIStackView()
        buttonStack.axis = .horizontal
        buttonStack.spacing = 16

        updatePlayButtonTitle()
        playButton.addTarget(self, action: #selector(playTapped), for: .primaryActionTriggered)
        buttonStack.addArrangedSubview(playButton)

        restartButton.style(title: "From Beginning", icon: "arrow.counterclockwise", isPrimary: false)
        restartButton.addTarget(self, action: #selector(restartTapped), for: .primaryActionTriggered)
        buttonStack.addArrangedSubview(restartButton)

        isFavorite = item.userData?.isFavorite ?? false
        updateListButton()
        listButton.addTarget(self, action: #selector(listTapped), for: .primaryActionTriggered)
        buttonStack.addArrangedSubview(listButton)

        moreButton.style(title: "", icon: "ellipsis", isPrimary: false)
        moreButton.addTarget(self, action: #selector(moreTapped), for: .primaryActionTriggered)
        buttonStack.addArrangedSubview(moreButton)

        contentStack.addArrangedSubview(buttonStack)
        // The action buttons sit at the leading edge — scrolling up from the
        // far end of any row below must still reach them.
        contentStack.addRowFocusGuide(over: buttonStack, preferring: [playButton])

        // Synopsis — measured line, never a wall of text
        if let overview = item.overview, !overview.isEmpty {
            let synopsisLabel = UILabel()
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 6
            synopsisLabel.attributedText = NSAttributedString(string: overview, attributes: [
                .font: AppTheme.font(23),
                .foregroundColor: UIColor(white: 0.68, alpha: 1),
                .paragraphStyle: paragraph
            ])
            synopsisLabel.numberOfLines = 4

            let wrapper = UIView()
            wrapper.addSubview(synopsisLabel)
            synopsisLabel.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                synopsisLabel.topAnchor.constraint(equalTo: wrapper.topAnchor),
                synopsisLabel.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
                synopsisLabel.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
                synopsisLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 900)
            ])
            contentStack.addArrangedSubview(wrapper)
            editorialCascadeViews.append(wrapper)
        }

        // Hidden from the first frame — the entrance cascade reveals them.
        // (Hiding them later, at viewDidAppear, let them flash visible for a
        // frame and then blink out before rising in.)
        editorialCascadeViews.forEach { $0.alpha = 0 }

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
        track(Task { [weak self] in
            let logo = await ImageLoader.shared.loadImage(from: logoURL)
            guard let self, !Task.isCancelled else { return }

            if let logo {
                // Set width based on actual aspect ratio so view fits tightly
                let aspect = logo.size.width / logo.size.height
                let targetWidth = min(150 * aspect, 560)
                self.logoImageView.widthAnchor.constraint(equalToConstant: targetWidth).isActive = true
                self.logoImageView.image = logo
                self.revealTitleRepresentation(self.logoImageView)
            } else {
                // No logo art exists — the text title is the real title.
                self.revealTitleRepresentation(self.titleLabel)
            }
        })
    }

    private func addMeta(to stack: UIStackView, text: String) {
        let l = UILabel()
        l.text = text
        l.font = AppTheme.font(21, weight: .medium)
        l.textColor = UIColor(white: 0.62, alpha: 1)
        stack.addArrangedSubview(l)
    }

    /// Hairline-bordered certification chip ("TV-MA", "4K").
    private static func metaChip(_ text: String) -> UIView {
        let chip = PaddedLabel()
        chip.text = text
        chip.font = AppTheme.font(17, weight: .semibold)
        chip.textColor = UIColor(white: 0.78, alpha: 1)
        chip.textInsets = UIEdgeInsets(top: 3, left: 10, bottom: 3, right: 10)
        chip.layer.borderWidth = 1
        chip.layer.borderColor = UIColor(white: 1, alpha: 0.28).cgColor
        chip.layer.cornerRadius = 5
        chip.clipsToBounds = true
        return chip
    }

    // MARK: - Cast (focusable cells so scrolling works)

    private func setupCastSection() {
        let wrapper = UIView()

        let title = UILabel()
        title.attributedText = AppTheme.sectionHeader("Cast & Crew")
        title.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(title)

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 172, height: 248)
        layout.minimumInteritemSpacing = 26
        layout.minimumLineSpacing = 26

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.clipsToBounds = false
        cv.register(CastCell.self, forCellWithReuseIdentifier: "CastCell")
        cv.dataSource = self
        cv.delegate = self
        cv.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(cv)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: wrapper.topAnchor),
            title.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            cv.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 20),
            cv.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            cv.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            cv.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            cv.heightAnchor.constraint(equalToConstant: 270)
        ])

        // Force full width
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        wrapper.addRowFocusGuide(over: cv, preferring: [cv])
    }

    // MARK: - Data

    private func loadData() {
        if item.type == "Series" {
            // Show skeleton episodes while loading
            showEpisodeSkeletons()

            // Resolve the Play button label (e.g. "Resume S2:E5") in parallel
            // with the seasons fetch.
            track(Task { [weak self] in await self?.refreshNextUpEpisode() })

            track(Task { [weak self] in
                guard let self else { return }
                do {
                    let fetched = try await JellyfinAPI.shared.getSeasons(seriesId: self.item.id)
                    guard !Task.isCancelled else { return }
                    self.seasons = fetched
                    self.removeEpisodeSkeletons()
                    if !self.seasons.isEmpty {
                        self.setupSeasonPicker()
                        self.setupEpisodesSection()
                        self.selectSeason(self.seasons[0])
                    }
                    // Add cast after seasons/episodes for Series
                    if !self.castMembers.isEmpty {
                        self.setupCastSection()
                    }
                } catch {
                    Log.error(.detail, "loadData seasons: \(error)")
                    self.removeEpisodeSkeletons()
                }
            })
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
        label.attributedText = AppTheme.sectionHeader("Seasons")
        label.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(label)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.clipsToBounds = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(scroll)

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
        // Pills cluster at the leading edge; make the row reachable from any
        // horizontal position above/below.
        wrapper.addRowFocusGuide(over: scroll, preferring: [scroll])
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

        track(Task { [weak self] in
            guard let self else { return }
            do {
                let eps = try await JellyfinAPI.shared.getEpisodes(seriesId: self.item.id, seasonId: season.id)
                guard !Task.isCancelled else { return }
                self.episodes = eps
                self.rebuildEpisodeRows()
            } catch {
                Log.error(.detail, "Season episodes: \(error)")
                self.episodes = []
                self.rebuildEpisodeRows()
            }
        })
    }

    // MARK: - Episodes Section

    private func setupEpisodesSection() {
        let wrapper = UIView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.attributedText = AppTheme.sectionHeader("Episodes")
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

        contentStack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func rebuildEpisodeRows() {
        guard let stack = episodesStack else { return }
        // Cancel in-flight thumb loads first — rapid season flipping was
        // stacking orphaned downloads that kept dead rows alive.
        stack.arrangedSubviews.forEach { ($0 as? EpisodeRowView)?.cancelLoad() }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        var rows: [UIView] = []
        for (index, episode) in episodes.enumerated() {
            let row = EpisodeRowView(episode: episode)
            row.onSelect = { [weak self] ep in
                self?.playEpisode(ep)
            }
            stack.addArrangedSubview(row)
            rows.append(row)

            if index < episodes.count - 1 {
                let divider = UIView()
                divider.backgroundColor = UIColor.white.withAlphaComponent(0.08)
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(divider)
            }
        }

        // Stagger the list in — only the first screenful, so deep seasons
        // don't animate forever below the fold.
        Motion.cascade(Array(rows.prefix(6)), distance: 10, stagger: 0.04)
    }

    private func playEpisode(_ episode: JellyfinItem, fromBeginning: Bool = false) {
        track(Task { [weak self] in
            guard let self else { return }
            await self.playEpisodeResolved(episode, fromBeginning: fromBeginning)
        })
    }

    private func playEpisodeResolved(_ episode: JellyfinItem, fromBeginning: Bool = false) async {
        guard let url = await JellyfinAPI.shared.playbackURL(itemId: episode.id) else { return }
        let startTicks = fromBeginning ? 0 : (episode.userData?.playbackPositionTicks ?? 0)
        let displayTitle = "S\(episode.parentIndexNumber ?? 0)E\(episode.indexNumber ?? 0) - \(episode.name)"
        Log.debug(.detail, "Play \(displayTitle) startTicks=\(startTicks / 10_000_000)s")
        let playerVC = PlayerViewController(streamURL: url, itemId: episode.id, title: displayTitle, startPositionTicks: startTicks)
        playerVC.configureChapters(from: episode)
        playerVC.configureInfoPanel(from: episode)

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

    // MARK: - My List

    private var isFavorite = false

    private func updateListButton() {
        listButton.style(title: isFavorite ? "In My List" : "My List",
                         icon: isFavorite ? "checkmark" : "plus",
                         isPrimary: false)
    }

    /// Optimistic toggle — the UI flips immediately and reverts if the server
    /// write fails.
    @objc private func listTapped() {
        isFavorite.toggle()
        updateListButton()
        let target = isFavorite
        track(Task { [weak self] in
            guard let self else { return }
            do {
                try await JellyfinAPI.shared.setFavorite(itemId: self.item.id, favorite: target)
            } catch {
                Log.error(.detail, "setFavorite: \(error)")
                guard !Task.isCancelled else { return }
                self.isFavorite = !target
                self.updateListButton()
            }
        })
    }

    // MARK: - Actions

    /// Play the resolved item from 0:00, ignoring the resume position.
    @objc private func restartTapped() {
        if item.type == "Series" {
            if let next = nextUpEpisode { playEpisode(next, fromBeginning: true) }
            return
        }
        track(Task { [weak self] in
            guard let self else { return }
            guard let url = await JellyfinAPI.shared.playbackURL(itemId: self.item.id) else { return }
            let playerVC = PlayerViewController(
                streamURL: url, itemId: self.item.id,
                title: self.item.seriesName ?? self.item.name,
                startPositionTicks: 0
            )
            playerVC.configureChapters(from: self.item)
            playerVC.configureInfoPanel(from: self.item)
            self.present(playerVC, animated: true)
        })
    }

    /// Watched-state management. Clearing marks the item (or the whole
    /// series — Jellyfin cascades on a series id) unwatched AND resets
    /// every resume position.
    @objc private func moreTapped() {
        let isSeries = item.type == "Series"
        let sheet = UIAlertController(title: item.name, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: isSeries ? "Mark All Watched" : "Mark as Watched",
                                      style: .default) { [weak self] _ in
            self?.setPlayedAndRefresh(true)
        })
        sheet.addAction(UIAlertAction(
            title: isSeries ? "Reset Series Progress" : "Clear Progress (Mark Unwatched)",
            style: .destructive) { [weak self] _ in
            self?.setPlayedAndRefresh(false)
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(sheet, animated: true)
    }

    private func setPlayedAndRefresh(_ played: Bool) {
        track(Task { [weak self] in
            guard let self else { return }
            await JellyfinAPI.shared.setPlayed(itemId: self.item.id, played: played)
            // Same refresh path playback uses: re-fetch item + episodes,
            // and let Home's Continue Watching row update itself.
            self.refreshAfterPlayback()
            NotificationCenter.default.post(name: .playbackStateChanged, object: nil)
        })
    }

    @objc private func playTapped() {
        if item.type == "Series" {
            playSeriesFromBestEpisode()
            return
        }
        track(Task { [weak self] in
            guard let self else { return }
            guard let url = await JellyfinAPI.shared.playbackURL(itemId: self.item.id) else { return }
            let playerVC = PlayerViewController(
                streamURL: url, itemId: self.item.id,
                title: self.item.seriesName ?? self.item.name,
                startPositionTicks: self.item.userData?.playbackPositionTicks ?? 0
            )
            playerVC.configureChapters(from: self.item)
            playerVC.configureInfoPanel(from: self.item)
            self.present(playerVC, animated: true)
        })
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
        track(Task { [weak self] in
            guard let self else { return }
            defer { self.playButton.isEnabled = true }
            do {
                Log.debug(.detail, "Tap Play on series")
                var chosen = try await JellyfinAPI.shared.getNextUp(seriesId: seriesId)
                if chosen == nil {
                    Log.debug(.detail, "Tap NextUp → nil, falling back to first episode")
                    chosen = try await JellyfinAPI.shared.getFirstEpisode(seriesId: seriesId)
                }

                guard let episode = chosen else {
                    Log.error(.detail, "No playable episode found for series")
                    return
                }

                // Re-fetch the episode by ID so resume ticks reflect the server's
                // truth right now, not whatever was cached when NextUp ran.
                let fresh = (try? await JellyfinAPI.shared.getItem(id: episode.id)) ?? episode
                guard !Task.isCancelled else { return }
                Log.debug(.detail, "Tap-resolved play target: \(Self.episodeShortLabel(fresh))")
                self.playEpisode(fresh)
            } catch {
                Log.error(.detail, "playSeriesFromBestEpisode: \(error)")
            }
        })
    }

    /// Play is the primary action, but it's briefly disabled while a series
    /// resolves its NextUp episode — provide listButton as a fallback so focus
    /// never gets stranded on a disabled control.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        return [playButton, listButton]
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

    /// Entering the cast row always starts at the first person.
    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        castMembers.isEmpty ? nil : IndexPath(item: 0, section: 0)
    }
}

// MARK: - Cast Cell (focusable)

