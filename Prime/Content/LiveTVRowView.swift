import UIKit

/// One Live TV shelf: section header and a horizontal collection view of
/// channel cards. Cell reuse keeps only the visible
/// cards alive — the page used to instantiate every card in every section
/// up front (~800 views, each fetching its logo at init).
final class LiveTVRowView: UIView {

    var onSelect: ((XtreamStream) -> Void)?
    /// Fired as focus lands on a card — drives the "On Now" billboard.
    var onFocusStream: ((XtreamStream, String, LiveProgram?) -> Void)?
    /// Long-press on a card: Watch Live / Start Over / My Channels menu.
    var onLongPress: ((XtreamStream) -> Void)?

    private let titleLabel = UILabel()
    private let collectionView: UICollectionView

    private var entries: [(stream: XtreamStream, cleanName: String)] = []
    private var fallbackIcons: [Int: URL] = [:]
    /// Program data for this row's streams — applied to visible cells when
    /// it arrives, and to recycled cells at configure time.
    private var epg: [Int: LiveProgram] = [:]
    private var streamIds = Set<Int>()

    init(title: String) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 320, height: 200)
        layout.minimumInteritemSpacing = 32
        layout.minimumLineSpacing = 32
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.attributedText = AppTheme.sectionHeader(title)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.clipsToBounds = false
        // Full-width row: stop UIKit stacking the overscan inset on ours.
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(top: 0, left: Layout.screenPadding,
                                                   bottom: 0, right: Layout.trailingPadding)
        collectionView.register(LiveTVChannelCell.self,
                                forCellWithReuseIdentifier: LiveTVChannelCell.reuseId)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Layout.screenPadding),

            collectionView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 18),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: 224)
        ])

        // Reachable by vertical moves from any horizontal position.
        addRowFocusGuide(over: collectionView, preferring: [collectionView])

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.5
        collectionView.addGestureRecognizer(longPress)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        // The focused cell is the long-press target on tvOS.
        guard let cell = collectionView.visibleCells.first(where: { $0.isFocused }) as? LiveTVChannelCell,
              let entry = entries.first(where: { $0.stream.streamId == cell.streamId }) else { return }
        onLongPress?(entry.stream)
    }

    /// Replaces the row's channels. Clean names are computed once here, not
    /// per cell dequeue.
    func setStreams(_ streams: [XtreamStream], fallbackIcons: [Int: URL]) {
        self.fallbackIcons = fallbackIcons
        entries = streams.map { ($0, ChannelNames.clean($0.name)) }
        streamIds = Set(streams.map(\.streamId))
        collectionView.reloadData()
    }

    /// Merge arriving program data; update any visible cells it names.
    /// Off-screen cells pick it up from `epg` when they're configured.
    func applyEPG(_ delta: [Int: LiveProgram]) {
        var touched = false
        for (id, entry) in delta where streamIds.contains(id) {
            epg[id] = entry
            touched = true
        }
        guard touched else { return }
        for cell in collectionView.visibleCells {
            guard let cell = cell as? LiveTVChannelCell,
                  let entry = delta[cell.streamId] else { continue }
            cell.applyProgram(entry)
        }
    }

    var firstCard: UIView? {
        collectionView.cellForItem(at: IndexPath(item: 0, section: 0))
    }

    /// Stream ids of the cards currently on screen (harvest candidates).
    func visibleStreamIds() -> [Int] {
        collectionView.visibleCells
            .compactMap { ($0 as? LiveTVChannelCell)?.streamId }
            .filter { $0 != -1 }
    }

    /// A new live still landed for `streamId` — fade it onto the visible
    /// cell (recycled cells pick it up from the cache at configure time).
    func refreshStill(for streamId: Int) {
        guard streamIds.contains(streamId) else { return }
        for cell in collectionView.visibleCells {
            guard let cell = cell as? LiveTVChannelCell, cell.streamId == streamId else { continue }
            cell.applyFrames(ChannelStills.frames(for: streamId), animated: true)
        }
    }
}

extension LiveTVRowView: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        entries.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: LiveTVChannelCell.reuseId, for: indexPath) as! LiveTVChannelCell
        let entry = entries[indexPath.item]
        cell.configure(stream: entry.stream, cleanName: entry.cleanName,
                       fallbackIconURL: fallbackIcons[entry.stream.streamId],
                       program: epg[entry.stream.streamId])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        onSelect?(entries[indexPath.item].stream)
    }

    /// Entering the row from another row always starts at the first card.
    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        entries.isEmpty ? nil : IndexPath(item: 0, section: 0)
    }

    func collectionView(_ collectionView: UICollectionView,
                        didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let indexPath = context.nextFocusedIndexPath,
              indexPath.item < entries.count else { return }
        let entry = entries[indexPath.item]
        onFocusStream?(entry.stream, entry.cleanName, epg[entry.stream.streamId])
    }
}
