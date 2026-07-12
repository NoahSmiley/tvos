import UIKit

final class SearchResultsController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {

    let collectionView: UICollectionView
    private let emptyLabel = UILabel()
    /// The current query, so the empty state can name what found nothing.
    var query: String = ""
    var results: [JellyfinItem] = []
    var channels: [XtreamStream] = []
    var programs: [(stream: XtreamStream, program: LiveProgram)] = []
    var recordings: [DVRRecording] = []
    var onSelectRecording: ((DVRRecording) -> Void)?
    var onSelect: ((JellyfinItem) -> Void)?
    var onSelectChannel: ((XtreamStream) -> Void)?
    var onSelectProgram: ((XtreamStream, LiveProgram) -> Void)?

    override init(nibName: String?, bundle: Bundle?) {
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: Layout.posterSize.width,
                                 height: Layout.posterSize.height + 46)
        layout.minimumInteritemSpacing = Layout.cardSpacing
        layout.minimumLineSpacing = 48
        layout.sectionInset = UIEdgeInsets(top: 24, left: 48, bottom: 48, right: 48)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nibName, bundle: bundle)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collectionView.backgroundColor = .clear
        collectionView.register(MediaCardCell.self, forCellWithReuseIdentifier: "SearchCell")
        collectionView.register(LiveTVChannelCell.self, forCellWithReuseIdentifier: "SearchChannelCell")
        collectionView.register(SearchSectionHeader.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                withReuseIdentifier: "Header")
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        emptyLabel.font = AppTheme.font(22, weight: .medium)
        emptyLabel.textColor = UIColor(white: 0.5, alpha: 1)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 80),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -80)
        ])
    }

    /// Shows a "nothing found" message when every section is empty, so a query
    /// that isn't in the lineup reads as "no match" rather than a broken screen.
    func refreshEmptyState() {
        let hasResults = !results.isEmpty || !channels.isEmpty
            || !programs.isEmpty || !recordings.isEmpty
        if hasResults || query.count < 2 {
            emptyLabel.isHidden = true
        } else {
            emptyLabel.text = "No results for \u{201C}\(query)\u{201D}\nin your channels or library."
            emptyLabel.isHidden = false
        }
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { 4 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch section {
        case 0: return results.count
        case 1: return channels.count
        case 2: return programs.count
        default: return recordings.count
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.section == 0 {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "SearchCell", for: indexPath) as! MediaCardCell
            cell.configure(with: results[indexPath.item])
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "SearchChannelCell", for: indexPath) as! LiveTVChannelCell
        switch indexPath.section {
        case 1:
            let stream = channels[indexPath.item]
            cell.configure(stream: stream, cleanName: ChannelNames.clean(stream.name),
                           fallbackIconURL: nil,
                           program: EPGStore.shared.current(forStream: stream.streamId))
        case 2:
            let hit = programs[indexPath.item]
            cell.configure(stream: hit.stream, cleanName: ChannelNames.clean(hit.stream.name),
                           fallbackIconURL: nil, program: hit.program)
        default:
            let rec = recordings[indexPath.item]
            let stub = XtreamStream(name: rec.channelName, streamId: rec.streamId,
                                    streamIcon: rec.streamIcon, categoryId: nil,
                                    epgChannelId: nil, tvArchive: 1, tvArchiveDuration: nil)
            cell.configure(stream: stub, cleanName: rec.channelName, fallbackIconURL: nil,
                           program: LiveProgram(title: "\(rec.title) · \(rec.stateLabel)",
                                                desc: rec.desc, start: rec.start, end: rec.end))
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch indexPath.section {
        case 0: onSelect?(results[indexPath.item])
        case 1: onSelectChannel?(channels[indexPath.item])
        case 2:
            let hit = programs[indexPath.item]
            onSelectProgram?(hit.stream, hit.program)
        default: onSelectRecording?(recordings[indexPath.item])
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        indexPath.section == 0
            ? CGSize(width: Layout.posterSize.width, height: Layout.posterSize.height + 46)
            : CGSize(width: 320, height: 200)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> CGSize {
        let count = [results.count, channels.count, programs.count, recordings.count][section]
        return count == 0 ? .zero : CGSize(width: collectionView.bounds.width, height: 56)
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind, withReuseIdentifier: "Header", for: indexPath) as! SearchSectionHeader
        header.label.text = ["MOVIES & SHOWS", "LIVE CHANNELS", "LIVE PROGRAMS", "RECORDINGS"][indexPath.section]
        return header
    }

    func focusResults() {
        // no-op: focus flows naturally into whichever section has results
    }
}

extension SearchResultsController: UICollectionViewDelegateFlowLayout {}

/// Small-caps section label for the unified results grid.
final class SearchSectionHeader: UICollectionReusableView {
    let label = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = AppTheme.font(18, weight: .bold)
        label.textColor = UIColor(white: 0.45, alpha: 1)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
