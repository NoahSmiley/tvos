import UIKit

final class LibraryViewController: UIViewController {

    private let libraryType: LibraryType
    private let collectionView: UICollectionView
    private var items: [JellyfinItem] = []
    private var isLoading = false
    private var totalItems = 0
    private var skeletonGrid: SkeletonGridView?
    private let headerLabel = UILabel()
    private let subtitleLabel = UILabel()
    /// Focus-driven backdrop wash — the focused title's art fills the top of
    /// the page behind scrims, Apple TV-app style. A bare grid on a black
    /// void read as unfinished.
    private let backdropView = UIImageView()
    private let backdropScrim = CAGradientLayer()
    private let backdropSide = CAGradientLayer()
    private var backdropTask: Task<Void, Never>?
    private var backdropItemId: String?
    private var errorCard: EmptyStateView?
    private var loadTask: Task<Void, Never>?

    init(libraryType: LibraryType) {
        self.libraryType = libraryType

        let layout = UICollectionViewFlowLayout()
        // Matches the home-row poster card so the whole app shares one scale.
        layout.itemSize = CGSize(width: Layout.posterSize.width,
                                 height: Layout.posterSize.height + 46)
        layout.minimumInteritemSpacing = Layout.cardSpacing
        layout.minimumLineSpacing = 48
        layout.sectionInset = UIEdgeInsets(top: 12, left: Layout.screenPadding,
                                           bottom: 60, right: Layout.trailingPadding)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }


    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupBackdrop()
        setupHeader()
        setupCollectionView()
        showSkeleton()
        loadItems()
    }

    private func setupBackdrop() {
        backdropView.contentMode = .scaleAspectFill
        backdropView.clipsToBounds = true
        backdropView.alpha = 0
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropView)

        backdropScrim.colors = [
            UIColor.black.withAlphaComponent(0.45).cgColor,
            UIColor.black.withAlphaComponent(0.72).cgColor,
            AppTheme.background.cgColor
        ]
        backdropScrim.locations = [0.0, 0.55, 1.0]
        backdropView.layer.addSublayer(backdropScrim)

        backdropSide.colors = [
            UIColor(white: 0.01, alpha: 0.85).cgColor,
            UIColor.clear.cgColor
        ]
        backdropSide.locations = [0.0, 0.6]
        backdropSide.startPoint = CGPoint(x: 0, y: 0.5)
        backdropSide.endPoint = CGPoint(x: 1, y: 0.5)
        backdropView.layer.addSublayer(backdropSide)

        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.62)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropScrim.frame = backdropView.bounds
        backdropSide.frame = backdropView.bounds
        CATransaction.commit()
    }

    /// Crossfades to the focused item's backdrop; series fall back to their
    /// primary art when no backdrop exists.
    private func showBackdrop(for item: JellyfinItem) {
        guard item.id != backdropItemId else { return }
        backdropItemId = item.id
        subtitleLabel.text = [item.seriesName ?? item.name,
                              item.productionYear.map(String.init)]
            .compactMap { $0 }.joined(separator: "  ·  ")

        backdropTask?.cancel()
        let url = JellyfinAPI.shared.imageURL(itemId: item.id, imageType: "Backdrop", maxWidth: 2560)
        backdropTask = Task { [weak self] in
            let image = await ImageLoader.shared.loadImage(from: url)
            guard let self, !Task.isCancelled, self.backdropItemId == item.id else { return }
            guard let image else {
                UIView.animate(withDuration: 0.4) { self.backdropView.alpha = 0 }
                return
            }
            UIView.transition(with: self.backdropView, duration: 0.5,
                              options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.backdropView.image = image
                self.backdropView.alpha = 1
            }
        }
    }

    deinit { loadTask?.cancel() }

    private func showSkeleton() {
        let grid = SkeletonGridView(columns: 5, rows: 2)
        grid.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 44),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Layout.trailingPadding)
        ])
        skeletonGrid = grid
    }

    private func removeSkeleton() {
        guard let grid = skeletonGrid else { return }
        UIView.animate(withDuration: 0.3) {
            grid.alpha = 0
        } completion: { _ in
            grid.removeFromSuperview()
        }
        skeletonGrid = nil
    }

    private func setupHeader() {
        headerLabel.text = libraryType.title
        headerLabel.font = AppTheme.font(54, weight: .bold)
        headerLabel.textColor = .white
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerLabel)

        subtitleLabel.font = AppTheme.font(22, weight: .medium)
        subtitleLabel.textColor = UIColor(white: 0.6, alpha: 1)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 68),
            headerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            subtitleLabel.firstBaselineAnchor.constraint(equalTo: headerLabel.firstBaselineAnchor),
            subtitleLabel.leadingAnchor.constraint(equalTo: headerLabel.trailingAnchor, constant: 24)
        ])
    }

    private func setupCollectionView() {
        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        // Full-width grid: stop UIKit adding the 60pt overscan inset on top of
        // the section insets, which pushed the grid 60pt right of the header.
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.register(MediaCardCell.self, forCellWithReuseIdentifier: "MediaCell")
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 32),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    /// Entering the library lands on the grid, not whatever wins geometry.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        items.isEmpty ? super.preferredFocusEnvironments : [collectionView]
    }

    private func loadItems(startIndex: Int = 0) {
        guard !isLoading, JellyfinAPI.shared.isAuthenticated else { return }
        isLoading = true
        errorCard?.removeFromSuperview()
        errorCard = nil

        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoading = false }
            do {
                let response = try await JellyfinAPI.shared.getItems(
                    includeItemTypes: self.libraryType.jellyfinType,
                    sortBy: "DateCreated",
                    sortOrder: "Descending",
                    startIndex: startIndex,
                    limit: 50
                )
                guard !Task.isCancelled else { return }
                self.totalItems = response.totalRecordCount
                let start = self.items.count
                self.items.append(contentsOf: response.items)
                self.removeSkeleton()
                if start == 0 {
                    self.collectionView.reloadData()
                    if let first = self.items.first { self.showBackdrop(for: first) }
                } else {
                    // Appending pages must not reloadData: that reconfigures
                    // every visible cell (blank-flash + restarted loads) and
                    // churns the focus engine mid-scroll.
                    let paths = (start..<self.items.count).map { IndexPath(item: $0, section: 0) }
                    self.collectionView.performBatchUpdates {
                        self.collectionView.insertItems(at: paths)
                    }
                }
            } catch {
                Log.error(.jellyfin, "Library load failed: \(error)")
                self.removeSkeleton()
                // Only surface a full error card on the first page; a failed
                // pagination fetch shouldn't blow away already-loaded content.
                if startIndex == 0 { self.showError(error) }
            }
        }
    }

    private func showError(_ error: Error) {
        let card = EmptyStateView(
            icon: "rectangle.on.rectangle.slash",
            title: "Couldn't load \(libraryType.title)",
            message: error.localizedDescription,
            actionTitle: "Retry"
        ) { [weak self] in
            self?.showSkeleton()
            self?.loadItems()
        }
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 40),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        errorCard = card
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }
}

extension LibraryViewController: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "MediaCell", for: indexPath) as! MediaCardCell
        cell.configure(with: items[indexPath.item])

        // Pagination
        if indexPath.item >= items.count - 10 && items.count < totalItems {
            loadItems(startIndex: items.count)
        }

        return cell
    }

    /// The grid doesn't clip its bounds (focused cards need scale headroom),
    /// so scrolled cells slide up across the page-title zone — and the title
    /// showed through the gutters between cards. Fade it out as scrolling
    /// starts; the title belongs to the resting state.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let fade = max(0, 1 - scrollView.contentOffset.y / 80)
        headerLabel.alpha = fade
        subtitleLabel.alpha = fade
        // The wash follows the focused title at ANY scroll depth — it dims
        // to an ambient floor rather than vanishing (fading it out entirely
        // made it pointless one row in).
        backdropView.alpha = backdropView.image == nil ? 0
            : max(0.3, 1 - scrollView.contentOffset.y / 480)
    }

    func collectionView(_ collectionView: UICollectionView,
                        didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let indexPath = context.nextFocusedIndexPath,
              indexPath.item < items.count else { return }
        showBackdrop(for: items[indexPath.item])
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if let rootVC = parent as? RootViewController {
            let item = items[indexPath.item]
            let vc: UIViewController = item.type == "BoxSet"
                ? CollectionViewController(item: item)
                : DetailViewController(item: item)
            rootVC.showDetail(vc)
        }
    }
}

extension LibraryViewController: UICollectionViewDataSourcePrefetching {
    /// Warm the poster cache for cells the scroll is about to reach — the
    /// loader dedupes, so the configure-time load becomes a cache hit.
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for path in indexPaths where path.item < items.count {
            let item = items[path.item]
            Task { _ = await ImageLoader.shared.loadImage(from: item.bestPosterURL) }
        }
    }
}
