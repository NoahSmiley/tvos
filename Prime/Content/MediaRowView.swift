import UIKit

final class MediaRowView: UIView {

    weak var delegate: MediaRowDelegate?

    private let titleLabel = UILabel()
    private let collectionView: UICollectionView
    private let style: MediaRowStyle
    private var items: [JellyfinItem] = []

    private static let posterCellId = "PosterCell"
    private static let thumbCellId = "ThumbCell"

    init(title: String, style: MediaRowStyle = .poster) {
        self.style = style

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        // Generous gutters — negative space reads as expensive.
        layout.minimumInteritemSpacing = 56
        layout.minimumLineSpacing = 56

        switch style {
        case .poster:
            layout.itemSize = CGSize(width: 440, height: 660)
        case .thumbnail:
            layout.itemSize = CGSize(width: 540, height: 372)
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: .zero)

        // Row headers: slightly tighter tracking + a touch softer than pure
        // white reads as 'designed', the way Apple labels its shelves.
        titleLabel.attributedText = NSAttributedString(string: title, attributes: [
            .font: AppTheme.font(28, weight: .bold),
            .foregroundColor: UIColor(white: 0.95, alpha: 1),
            .kern: -0.3
        ])

        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.clipsToBounds = false
        collectionView.register(MediaCardCell.self, forCellWithReuseIdentifier: Self.posterCellId)
        collectionView.register(ThumbnailCardCell.self, forCellWithReuseIdentifier: Self.thumbCellId)
        collectionView.dataSource = self
        collectionView.delegate = self

        addSubview(titleLabel)
        addSubview(collectionView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        let rowHeight: CGFloat = style == .poster ? 700 : 400

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),

            collectionView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 20),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: rowHeight)
        ])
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
        delegate?.mediaRowDidSelectItem(items[indexPath.item])
    }
}
