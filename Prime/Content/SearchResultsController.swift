import UIKit

final class SearchResultsController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {

    let collectionView: UICollectionView
    var results: [JellyfinItem] = []
    var channels: [XtreamStream] = []
    var programs: [(stream: XtreamStream, program: LiveProgram)] = []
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
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { 3 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch section {
        case 0: return results.count
        case 1: return channels.count
        default: return programs.count
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.section == 0 {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "SearchCell", for: indexPath) as! MediaCardCell
            cell.configure(with: results[indexPath.item])
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "SearchChannelCell", for: indexPath) as! LiveTVChannelCell
        if indexPath.section == 1 {
            let stream = channels[indexPath.item]
            cell.configure(stream: stream, cleanName: ChannelNames.clean(stream.name),
                           fallbackIconURL: nil,
                           program: EPGStore.shared.current(forStream: stream.streamId))
        } else {
            let hit = programs[indexPath.item]
            cell.configure(stream: hit.stream, cleanName: ChannelNames.clean(hit.stream.name),
                           fallbackIconURL: nil, program: hit.program)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch indexPath.section {
        case 0: onSelect?(results[indexPath.item])
        case 1: onSelectChannel?(channels[indexPath.item])
        default:
            let hit = programs[indexPath.item]
            onSelectProgram?(hit.stream, hit.program)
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
        let count = [results.count, channels.count, programs.count][section]
        return count == 0 ? .zero : CGSize(width: collectionView.bounds.width, height: 56)
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind, withReuseIdentifier: "Header", for: indexPath) as! SearchSectionHeader
        header.label.text = ["MOVIES & SHOWS", "LIVE CHANNELS", "LIVE PROGRAMS"][indexPath.section]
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
