import UIKit

final class MediaRowView: UIView {

    weak var delegate: MediaRowDelegate?

    /// When set, selection calls this instead of the delegate — for rows whose
    /// cards act immediately (Continue Watching resumes playback, not browse).
    var onSelect: ((JellyfinItem) -> Void)?

    private let titleLabel = UILabel()
    private let collectionView: UICollectionView
    private let style: MediaRowStyle
    private var items: [JellyfinItem] = []

    private static let posterCellId = "PosterCell"
    private static let thumbCellId = "ThumbCell"

    /// `inset` is the full-bleed leading margin — the row spans the entire
    /// screen and cards scroll out the right edge, but content begins past the
    /// floating nav rail.
    init(title: String, style: MediaRowStyle = .poster, inset: CGFloat = Layout.screenPadding) {
        self.style = style

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = Layout.cardSpacing
        layout.minimumLineSpacing = Layout.cardSpacing

        switch style {
        case .poster:
            // Poster (2:3) + room for the focus-revealed title below.
            layout.itemSize = CGSize(width: Layout.posterSize.width,
                                     height: Layout.posterSize.height + 46)
        case .thumbnail:
            // 16:9 thumb + two lines of metadata.
            layout.itemSize = CGSize(width: Layout.thumbWidth,
                                     height: Layout.thumbWidth * 9 / 16 + 72)
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: .zero)

        titleLabel.attributedText = AppTheme.sectionHeader(title)

        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.clipsToBounds = false
        // The row spans the full screen width, so UIKit would silently add the
        // 60pt overscan safe-area to our inset — shifting every card 60pt
        // right of the row header. The inset below is the whole margin.
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: Layout.trailingPadding)
        collectionView.register(MediaCardCell.self, forCellWithReuseIdentifier: Self.posterCellId)
        collectionView.register(ThumbnailCardCell.self, forCellWithReuseIdentifier: Self.thumbCellId)
        collectionView.dataSource = self
        collectionView.delegate = self

        addSubview(titleLabel)
        addSubview(collectionView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        // Headroom above the cards so the focus scale-up never clips.
        let rowHeight: CGFloat = layout.itemSize.height + 30

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),

            collectionView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 22),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: rowHeight)
        ])

        // Vertical moves reach this row from any horizontal position, even
        // when no card sits directly above/below the press.
        addRowFocusGuide(over: collectionView, preferring: [collectionView])

        // The crown moves between titles — refresh visible cards in place
        // (no reload; focus stays put).
        crownObserver = NotificationCenter.default.addObserver(
            forName: .favoritePickChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            for indexPath in self.collectionView.indexPathsForVisibleItems {
                guard indexPath.item < self.items.count else { continue }
                (self.collectionView.cellForItem(at: indexPath) as? MediaCardCell)?
                    .configure(with: self.items[indexPath.item])
            }
        }
    }

    private var crownObserver: NSObjectProtocol?

    deinit {
        if let crownObserver {
            NotificationCenter.default.removeObserver(crownObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ items: [JellyfinItem]) {
        // Preserve focus across reloads. When this row refreshes (e.g. Continue
        // Watching after playback) while a card is focused, a bare reloadData()
        // drops focus to an unpredictable element. Remember the focused index
        // and ask the focus engine to land back on it after the reload.
        let focusedIndex = collectionView.indexPathsForVisibleItems
            .first { collectionView.cellForItem(at: $0)?.isFocused == true }?.item

        self.items = items
        collectionView.reloadData()

        guard let focusedIndex, !items.isEmpty else { return }
        let target = min(focusedIndex, items.count - 1)
        collectionView.layoutIfNeeded()
        pendingFocusIndex = target
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// Index the focus engine should land on after a reload, consumed once.
    private var pendingFocusIndex: Int?

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let idx = pendingFocusIndex,
           let cell = collectionView.cellForItem(at: IndexPath(item: idx, section: 0)) {
            pendingFocusIndex = nil
            return [cell]
        }
        return super.preferredFocusEnvironments
    }
}

extension MediaRowView: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let item = items[indexPath.item]

        switch style {
        case .poster:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.posterCellId, for: indexPath) as! MediaCardCell
            cell.configure(with: item)
            return cell
        case .thumbnail:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.thumbCellId, for: indexPath) as! ThumbnailCardCell
            cell.configure(with: item)
            return cell
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let item = items[indexPath.item]
        if let onSelect {
            onSelect(item)
        } else {
            let source = (collectionView.cellForItem(at: indexPath) as? MediaCardCell)?.zoomSourceView
                ?? collectionView.cellForItem(at: indexPath)
            delegate?.mediaRowDidSelectItem(item, from: source)
        }
    }

    /// Entering the row from another row always starts at the first card —
    /// predictable over clever. (Returning from a detail page still lands on
    /// the exact card you left; that restore targets the cell directly.)
    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        items.isEmpty ? nil : IndexPath(item: 0, section: 0)
    }
}
