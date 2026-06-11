import UIKit

/// The full program guide: channels down, time across — the TiviMate/cable
/// grid, in the app's design language. Rows are reused collection cells;
/// program blocks lay out absolutely on a shared time scale, and every row
/// (plus the ruler and now-line) follows one master horizontal offset driven
/// by wherever focus lands.
final class GuideViewController: UIViewController {

    private struct Channel {
        let stream: XtreamStream
        let cleanName: String
    }

    // 12-hour window starting 2h back, half-hour aligned.
    private let windowStart: Date
    private let windowEnd: Date
    /// Points per minute.
    static let scale: CGFloat = 8
    static let chipWidth: CGFloat = 240

    private let sections: [(name: String, streams: [XtreamStream])]
    private let fallbackIcons: [Int: URL]
    private let onPlayLive: (XtreamStream) -> Void
    private let onPlayTimeshift: (XtreamStream, LiveProgram) -> Void

    private var channels: [Channel] = []
    private var filterButtons: [UIButton] = []
    private var selectedFilter = 0

    private let collectionView: UICollectionView
    private let rulerScroll = UIScrollView()
    private let rulerContent = UIView()
    private let gridScroll = UIScrollView()
    private let nowLine = UIView()
    private var masterOffset: CGFloat = 90 * GuideViewController.scale
    private var nowLineTimer: Timer?

    // Details header — names whatever the focus is on (channel, program,
    // time, synopsis). The YouTube TV pattern; without it a grid of blocks
    // never tells you where you are.
    private let detailLogo = UIImageView()
    private let detailChannelLabel = UILabel()
    private let detailTitleLabel = UILabel()
    private let detailMetaLabel = UILabel()
    private let detailDescLabel = UILabel()
    private var detailLogoTask: Task<Void, Never>?
    private weak var highlightedRow: GuideRowCell?

    init(sections: [(name: String, streams: [XtreamStream])],
         fallbackIcons: [Int: URL],
         onPlayLive: @escaping (XtreamStream) -> Void,
         onPlayTimeshift: @escaping (XtreamStream, LiveProgram) -> Void) {
        self.sections = sections
        self.fallbackIcons = fallbackIcons
        self.onPlayLive = onPlayLive
        self.onPlayTimeshift = onPlayTimeshift

        // Align to the previous half hour for a clean ruler. (Floor the raw
        // epoch: Calendar's bySetting(.second) searches FORWARD and shifted
        // every ruler mark a minute late.)
        let aligned = Date(timeIntervalSinceReferenceDate:
            floor(Date().timeIntervalSinceReferenceDate / 1800) * 1800)
        windowStart = aligned.addingTimeInterval(-2 * 3600)
        windowEnd = aligned.addingTimeInterval(10 * 3600)

        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 10
        layout.itemSize = CGSize(width: 1920 - Layout.screenPadding - 40, height: 84)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { nowLineTimer?.invalidate() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.background
        observeBackgroundTheme { [weak self] color in self?.view.backgroundColor = color }
        buildHeader()
        buildRuler()
        buildList()
        applyFilter(0)

        #if DEBUG
        // Visual test rig (sim remote input is unusable): walks focus down
        // the rows on a timer, then fires select on the focused block —
        // screenshots taken externally verify chip/header/playback.
        if ProcessInfo.processInfo.environment["PRIME_GUIDE_WALK"] != nil {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                for step in 0..<4 {
                    await MainActor.run {
                        guard let self, !self.channels.isEmpty else { return }
                        let target = min(step * 2, self.channels.count - 1)
                        let path = IndexPath(item: target, section: 0)
                        self.collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
                        self.collectionView.layoutIfNeeded()
                        if let cell = self.collectionView.cellForItem(at: path) as? GuideRowCell {
                            self.debugFocusBlock = cell.bestBlock
                            // Request the CELL — it forwards into its on-now
                            // block via preferredFocusEnvironments.
                            UIFocusSystem.focusSystem(for: self)?.requestFocusUpdate(to: cell)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem
                                let name = (focused as? UIView).map { String(describing: Swift.type(of: $0)) } ?? "nil"
                                Log.info(.liveTV, "WALK step=\(step) focused=\(name)")
                            }
                        } else {
                            Log.info(.liveTV, "WALK step=\(step) NO CELL")
                        }
                    }
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                }
                await MainActor.run {
                    guard let self else { return }
                    (self.debugFocusBlock as? UIControl)?.sendActions(for: .primaryActionTriggered)
                }
            }
        }
        #endif

        nowLineTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.positionNowLine()
        }

        // On providers without xmltv, guide data trickles in from the paced
        // per-channel sweep AFTER the grid is built. Refill empty rows for
        // the first couple of minutes (never the row the user is focused on).
        var refreshes = 0
        Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            refreshes += 1
            if refreshes > 10 { timer.invalidate(); return }
            let stale = self.collectionView.indexPathsForVisibleItems.filter { path in
                guard path.item < self.channels.count else { return false }
                guard let cell = self.collectionView.cellForItem(at: path),
                      !cell.containsFocusedView else { return false }
                let id = self.channels[path.item].stream.streamId
                return cell.tag == 0 && !EPGStore.shared.programs(forStream: id).isEmpty
            }
            if !stale.isEmpty { self.collectionView.reloadItems(at: stale) }
            // The header seeded before guide data arrived stays "No guide
            // data" until a block takes focus — refresh it once data lands.
            if self.detailTitleLabel.text == "No guide data", self.highlightedRow == nil,
               let first = self.channels.first {
                self.seedDetails(stream: first.stream, cleanName: first.cleanName)
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        rulerScroll.contentOffset = CGPoint(x: masterOffset, y: 0)
        gridScroll.contentOffset = CGPoint(x: masterOffset, y: 0)
        positionNowLine()
    }

    // MARK: - Header (title + filter pills)

    private let filterStack = UIStackView()

    private func buildHeader() {
        let title = UILabel()
        title.text = "Guide"
        title.font = AppTheme.font(54, weight: .bold)
        title.textColor = .white
        title.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)

        filterStack.axis = .horizontal
        filterStack.spacing = 14
        filterStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filterStack)

        var names = ["All", "My Channels"]
        names.append(contentsOf: sections.map { $0.name })
        for (i, name) in names.enumerated() {
            var config = UIButton.Configuration.plain()
            config.title = name
            config.background.cornerRadius = 15
            config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18)
            let button = UIButton(configuration: config)
            button.tag = i
            button.addTarget(self, action: #selector(filterTapped(_:)), for: .primaryActionTriggered)
            button.configurationUpdateHandler = { [weak self] btn in
                guard var config = btn.configuration else { return }
                let selected = (self?.selectedFilter == btn.tag)
                let focused = btn.isFocused
                config.background.backgroundColor = focused ? .white
                    : (selected ? UIColor(white: 0.22, alpha: 1) : UIColor(white: 0.08, alpha: 1))
                config.baseForegroundColor = focused ? .black : (selected ? .white : UIColor(white: 0.55, alpha: 1))
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
                    var attr = attr
                    attr.font = AppTheme.font(20, weight: .semibold)
                    return attr
                }
                btn.configuration = config
                btn.transform = focused ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
            }
            filterStack.addArrangedSubview(button)
            filterButtons.append(button)
        }

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 64),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            filterStack.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            filterStack.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 44)
        ])

        buildDetailHeader(below: title)
    }

    private func buildDetailHeader(below title: UIView) {
        detailLogo.contentMode = .scaleAspectFit
        detailLogo.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailLogo)

        detailChannelLabel.font = AppTheme.font(17, weight: .semibold)
        detailChannelLabel.textColor = UIColor(white: 0.5, alpha: 1)
        detailChannelLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailChannelLabel)

        detailTitleLabel.font = AppTheme.font(32, weight: .bold)
        detailTitleLabel.textColor = .white
        detailTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailTitleLabel)

        detailMetaLabel.font = AppTheme.font(19, weight: .medium)
        detailMetaLabel.textColor = UIColor(white: 0.55, alpha: 1)
        detailMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailMetaLabel)

        detailDescLabel.font = AppTheme.font(19)
        detailDescLabel.textColor = UIColor(white: 0.62, alpha: 1)
        detailDescLabel.numberOfLines = 2
        detailDescLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailDescLabel)

        NSLayoutConstraint.activate([
            detailLogo.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            detailLogo.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 30),
            detailLogo.widthAnchor.constraint(equalToConstant: 88),
            detailLogo.heightAnchor.constraint(equalToConstant: 60),

            detailChannelLabel.leadingAnchor.constraint(equalTo: detailLogo.trailingAnchor, constant: 20),
            detailChannelLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 28),

            detailTitleLabel.leadingAnchor.constraint(equalTo: detailLogo.trailingAnchor, constant: 20),
            detailTitleLabel.topAnchor.constraint(equalTo: detailChannelLabel.bottomAnchor, constant: 2),
            detailTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -600),

            detailMetaLabel.leadingAnchor.constraint(equalTo: detailTitleLabel.trailingAnchor, constant: 24),
            detailMetaLabel.firstBaselineAnchor.constraint(equalTo: detailTitleLabel.firstBaselineAnchor),

            detailDescLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding + 1060),
            detailDescLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 28),
            detailDescLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Layout.trailingPadding)
        ])
    }

    #if DEBUG
    private var debugFocusBlock: UIView?
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let debugFocusBlock { return [debugFocusBlock] }
        return super.preferredFocusEnvironments
    }
    #endif

    /// Focus landed on a row/block — rewrite the header and track the chip.
    private func showDetails(stream: XtreamStream, cleanName: String,
                             program: LiveProgram?, fallbackIcon: URL?,
                             in cell: GuideRowCell?) {
        if let cell, highlightedRow !== cell {
            highlightedRow?.setRowHighlighted(false)
            cell.setRowHighlighted(true)
            highlightedRow = cell
        }

        detailChannelLabel.attributedText = NSAttributedString(
            string: cleanName.uppercased(), attributes: [.kern: 1.6])
        detailTitleLabel.text = program?.title ?? "No guide data"
        if let program {
            let f = XtreamAPI.epgDisplayFormatter
            var meta = "\(f.string(from: program.start)) – \(f.string(from: program.end))"
            if program.isOnNow, let mins = program.minutesRemaining { meta += "  ·  \(mins)m left" }
            if program.isPast, stream.hasArchive { meta += "  ·  Catch up" }
            detailMetaLabel.text = meta
            detailDescLabel.text = (program.desc == program.title) ? nil : program.desc
        } else {
            detailMetaLabel.text = nil
            detailDescLabel.text = nil
        }

        detailLogoTask?.cancel()
        let iconStr = stream.streamIcon ?? ""
        let isGeneric = iconStr.lowercased().contains("/4k.png")
        guard let url = isGeneric ? fallbackIcon : URL(string: iconStr) else {
            detailLogo.image = nil
            return
        }
        detailLogoTask = Task { [weak self] in
            let img = await ImageLoader.shared.loadImage(from: url)
            guard let self, !Task.isCancelled, let img else { return }
            let (isDark, _) = await ImageLoader.cachedLogoAnalysis(for: img, key: url.absoluteString)
            guard !Task.isCancelled else { return }
            self.detailLogo.image = isDark ? img.withRenderingMode(.alwaysTemplate) : img
            self.detailLogo.tintColor = isDark ? .white : nil
        }
    }

    @objc private func filterTapped(_ sender: UIButton) {
        applyFilter(sender.tag)
    }

    private func applyFilter(_ index: Int) {
        selectedFilter = index
        filterButtons.forEach { $0.setNeedsUpdateConfiguration() }

        let streams: [XtreamStream]
        switch index {
        case 0:
            var seen = Set<Int>()
            streams = sections.flatMap { $0.streams }.filter { seen.insert($0.streamId).inserted }
        case 1:
            streams = LiveFavorites.load()
        default:
            let sectionIndex = index - 2
            streams = sectionIndex < sections.count ? sections[sectionIndex].streams : []
        }
        channels = streams.map { Channel(stream: $0, cleanName: ChannelNames.clean($0.name)) }
        collectionView.reloadData()
        collectionView.setContentOffset(.zero, animated: false)

        // Header never sits empty: seed it with the first channel's on-now.
        if let first = channels.first {
            seedDetails(stream: first.stream, cleanName: first.cleanName)
        }
    }

    private func seedDetails(stream: XtreamStream, cleanName: String) {
        let program = EPGStore.shared.current(forStream: stream.streamId)
        showDetails(stream: stream, cleanName: cleanName, program: program,
                    fallbackIcon: fallbackIcons[stream.streamId], in: nil)
    }

    // MARK: - Ruler

    private func buildRuler() {
        rulerScroll.isUserInteractionEnabled = false
        rulerScroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rulerScroll)
        rulerContent.translatesAutoresizingMaskIntoConstraints = false
        rulerScroll.addSubview(rulerContent)

        let totalMinutes = CGFloat(windowEnd.timeIntervalSince(windowStart) / 60)
        let width = totalMinutes * Self.scale

        var mark = windowStart
        while mark < windowEnd {
            let label = UILabel()
            label.text = XtreamAPI.epgDisplayFormatter.string(from: mark)
            label.font = AppTheme.font(18, weight: .semibold)
            label.textColor = UIColor(white: 0.45, alpha: 1)
            label.frame = CGRect(
                x: CGFloat(mark.timeIntervalSince(windowStart) / 60) * Self.scale,
                y: 0, width: 200, height: 28)
            rulerContent.addSubview(label)
            mark = mark.addingTimeInterval(30 * 60)
        }

        NSLayoutConstraint.activate([
            rulerScroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 252),
            rulerScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor,
                                                 constant: Layout.screenPadding + Self.chipWidth + 16),
            rulerScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rulerScroll.heightAnchor.constraint(equalToConstant: 28),
            rulerContent.topAnchor.constraint(equalTo: rulerScroll.contentLayoutGuide.topAnchor),
            rulerContent.bottomAnchor.constraint(equalTo: rulerScroll.contentLayoutGuide.bottomAnchor),
            rulerContent.leadingAnchor.constraint(equalTo: rulerScroll.contentLayoutGuide.leadingAnchor),
            rulerContent.trailingAnchor.constraint(equalTo: rulerScroll.contentLayoutGuide.trailingAnchor),
            rulerContent.widthAnchor.constraint(equalToConstant: width),
            rulerContent.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    // MARK: - List

    private func buildList() {
        // Faint half-hour verticals give the timeline its grid skeleton —
        // without them the blocks float in undifferentiated space.
        gridScroll.isUserInteractionEnabled = false
        gridScroll.clipsToBounds = true
        gridScroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(gridScroll)
        let gridContent = UIView()
        gridContent.translatesAutoresizingMaskIntoConstraints = false
        gridScroll.addSubview(gridContent)
        let totalMinutes = CGFloat(windowEnd.timeIntervalSince(windowStart) / 60)
        var mark = windowStart
        while mark < windowEnd {
            let line = UIView()
            line.backgroundColor = UIColor(white: 1, alpha: 0.05)
            line.frame = CGRect(x: CGFloat(mark.timeIntervalSince(windowStart) / 60) * Self.scale,
                                y: 0, width: 1, height: 2000)
            gridContent.addSubview(line)
            mark = mark.addingTimeInterval(30 * 60)
        }
        NSLayoutConstraint.activate([
            gridScroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 292),
            gridScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor,
                                                constant: Layout.screenPadding + Self.chipWidth + 16),
            gridScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gridScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            gridContent.topAnchor.constraint(equalTo: gridScroll.contentLayoutGuide.topAnchor),
            gridContent.bottomAnchor.constraint(equalTo: gridScroll.contentLayoutGuide.bottomAnchor),
            gridContent.leadingAnchor.constraint(equalTo: gridScroll.contentLayoutGuide.leadingAnchor),
            gridContent.trailingAnchor.constraint(equalTo: gridScroll.contentLayoutGuide.trailingAnchor),
            gridContent.widthAnchor.constraint(equalToConstant: totalMinutes * Self.scale),
            gridContent.heightAnchor.constraint(equalTo: gridScroll.heightAnchor)
        ])

        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 60, right: 0)
        collectionView.register(GuideRowCell.self, forCellWithReuseIdentifier: GuideRowCell.reuseId)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor, constant: 292),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // The "now" cursor across the grid.
        nowLine.backgroundColor = AppTheme.accent.withAlphaComponent(0.55)
        nowLine.layer.cornerRadius = 1
        view.addSubview(nowLine)
    }

    private func positionNowLine() {
        let minutes = CGFloat(Date().timeIntervalSince(windowStart) / 60)
        let x = Layout.screenPadding + Self.chipWidth + 16 + minutes * Self.scale - masterOffset
        let visible = x >= Layout.screenPadding + Self.chipWidth
        nowLine.isHidden = !visible
        nowLine.frame = CGRect(x: x, y: 286, width: 2, height: view.bounds.height - 286)
    }

    /// Focus landed on a block starting at `start` — slide the whole grid so
    /// the block sits comfortably in view. One offset rules every row.
    private func focusMoved(toBlockAt start: Date) {
        let minutes = max(0, CGFloat(start.timeIntervalSince(windowStart) / 60) - 40)
        let target = minutes * Self.scale
        guard abs(target - masterOffset) > 1 else { return }
        masterOffset = target
        UIView.animate(withDuration: 0.28, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.rulerScroll.contentOffset = CGPoint(x: target, y: 0)
            self.gridScroll.contentOffset = CGPoint(x: target, y: 0)
            for cell in self.collectionView.visibleCells {
                (cell as? GuideRowCell)?.setTimeOffset(target)
            }
            self.positionNowLine()
        }
    }

    // MARK: - Block actions

    private func blockSelected(stream: XtreamStream, program: LiveProgram) {
        if program.isOnNow {
            onPlayLive(stream)
        } else if program.isPast, stream.hasArchive {
            onPlayTimeshift(stream, program)
        } else {
            // Future (or past without archive): show details.
            let f = XtreamAPI.epgDisplayFormatter
            let when = "\(f.string(from: program.start)) – \(f.string(from: program.end))"
            let alert = UIAlertController(title: program.title,
                                          message: [when, program.desc].compactMap { $0 }.joined(separator: "\n\n"),
                                          preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: "Watch Channel Live", style: .default) { [weak self] _ in
                self?.onPlayLive(stream)
            })
            if !program.isPast, stream.hasArchive {
                let recorded = DVRStore.isRecorded(streamId: stream.streamId, start: program.start)
                alert.addAction(UIAlertAction(
                    title: recorded ? "Recorded" : "Record",
                    style: .default
                ) { _ in
                    if !recorded { DVRStore.add(stream: stream, program: program) }
                })
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            present(alert, animated: true)
        }
    }
}

extension GuideViewController: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        channels.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: GuideRowCell.reuseId, for: indexPath) as! GuideRowCell
        let channel = channels[indexPath.item]
        let programs = EPGStore.shared.programs(
            forStream: channel.stream.streamId,
            overlapping: windowStart...windowEnd)
        cell.configure(stream: channel.stream, cleanName: channel.cleanName,
                       fallbackIcon: fallbackIcons[channel.stream.streamId],
                       programs: programs, windowStart: windowStart, windowEnd: windowEnd,
                       timeOffset: masterOffset)
        cell.tag = programs.isEmpty ? 0 : 1
        cell.onBlockFocused = { [weak self, weak cell] start, program in
            guard let self, let cell else { return }
            if let start { self.focusMoved(toBlockAt: start) }
            self.showDetails(stream: channel.stream, cleanName: channel.cleanName,
                             program: program,
                             fallbackIcon: self.fallbackIcons[channel.stream.streamId],
                             in: cell)
        }
        cell.onBlockSelected = { [weak self] stream, program in self?.blockSelected(stream: stream, program: program) }

        // Empty row: pull this channel's full listing on demand — data
        // arrives exactly where the user is looking instead of whenever the
        // global sweep gets around to it.
        if programs.isEmpty {
            let streamId = channel.stream.streamId
            Task { [weak self] in
                guard await EPGStore.shared.fetchDeep(streamId: streamId) else { return }
                await MainActor.run {
                    guard let self else { return }
                    for path in self.collectionView.indexPathsForVisibleItems
                    where path.item < self.channels.count
                        && self.channels[path.item].stream.streamId == streamId {
                        if let cell = self.collectionView.cellForItem(at: path),
                           !cell.containsFocusedView {
                            self.collectionView.reloadItems(at: [path])
                        }
                    }
                }
            }
        }
        return cell
    }
}

// MARK: - Row cell

/// One channel's strip: fixed chip (logo, name, archive clock) + program
/// blocks on the shared timeline.
private final class GuideRowCell: UICollectionViewCell {

    static let reuseId = "GuideRowCell"

    var onBlockFocused: ((Date?, LiveProgram?) -> Void)?
    var onBlockSelected: ((XtreamStream, LiveProgram) -> Void)?

    private let chip = UIView()
    private let lane = UIView()
    private let logoView = UIImageView()
    private let nameLabel = UILabel()
    private let blockScroll = UIScrollView()
    private let blockContent = UIView()
    private var blockWidth: NSLayoutConstraint?
    private var logoTask: Task<Void, Never>?
    private var stream: XtreamStream?
    private var logoIsDark = false

    override init(frame: CGRect) {
        super.init(frame: frame)

        lane.backgroundColor = UIColor(white: 1, alpha: 0.03)
        lane.layer.cornerRadius = 10
        lane.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(lane)

        chip.backgroundColor = UIColor(white: 0.07, alpha: 1)
        chip.layer.cornerRadius = 12
        chip.layer.cornerCurve = .continuous
        chip.layer.borderWidth = 1
        chip.layer.borderColor = AppTheme.hairline.cgColor
        chip.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(chip)

        logoView.contentMode = .scaleAspectFit
        logoView.tintColor = UIColor(white: 0.3, alpha: 1)
        logoView.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(logoView)

        nameLabel.font = AppTheme.font(17, weight: .semibold)
        nameLabel.textColor = UIColor(white: 0.75, alpha: 1)
        nameLabel.numberOfLines = 2
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(nameLabel)

        // isScrollEnabled=false, NOT isUserInteractionEnabled=false: a
        // disabled-interaction ancestor makes every block inside UNFOCUSABLE
        // on tvOS — the root cause of the guide's dead navigation. Scrolling
        // stays programmatic (master offset); focus reaches the blocks.
        blockScroll.isScrollEnabled = false
        blockScroll.clipsToBounds = true
        blockScroll.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(blockScroll)
        blockContent.translatesAutoresizingMaskIntoConstraints = false
        blockScroll.addSubview(blockContent)

        let bw = blockContent.widthAnchor.constraint(equalToConstant: 0)
        blockWidth = bw

        NSLayoutConstraint.activate([
            lane.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            lane.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            lane.topAnchor.constraint(equalTo: contentView.topAnchor),
            lane.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            chip.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            chip.topAnchor.constraint(equalTo: contentView.topAnchor),
            chip.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            chip.widthAnchor.constraint(equalToConstant: GuideViewController.chipWidth),

            logoView.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 14),
            logoView.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            logoView.widthAnchor.constraint(equalToConstant: 52),
            logoView.heightAnchor.constraint(equalToConstant: 40),

            nameLabel.leadingAnchor.constraint(equalTo: logoView.trailingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -12),
            nameLabel.centerYAnchor.constraint(equalTo: chip.centerYAnchor),

            blockScroll.leadingAnchor.constraint(equalTo: chip.trailingAnchor, constant: 16),
            blockScroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            blockScroll.topAnchor.constraint(equalTo: contentView.topAnchor),
            blockScroll.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            blockContent.topAnchor.constraint(equalTo: blockScroll.contentLayoutGuide.topAnchor),
            blockContent.bottomAnchor.constraint(equalTo: blockScroll.contentLayoutGuide.bottomAnchor),
            blockContent.leadingAnchor.constraint(equalTo: blockScroll.contentLayoutGuide.leadingAnchor),
            blockContent.trailingAnchor.constraint(equalTo: blockScroll.contentLayoutGuide.trailingAnchor),
            blockContent.heightAnchor.constraint(equalTo: blockScroll.heightAnchor),
            bw
        ])

        // Vertical moves land on this row's nearest block, from any column.
        contentView.addRowFocusGuide(over: blockScroll, preferring: [blockContent])
    }

    required init?(coder: NSCoder) { fatalError() }

    var firstFocusableBlock: UIView? {
        blockContent.subviews.first { $0 is GuideBlockButton }
    }

    /// The block to land on when this row gains focus: the one airing now.
    var bestBlock: UIView? {
        let blocks = blockContent.subviews.compactMap { $0 as? GuideBlockButton }
        return blocks.first { $0.representsOnNow } ?? blocks.first
    }

    /// Cells are focus FORWARDERS: the engine focuses the row natively
    /// (vertical navigation just works), and the cell immediately hands
    /// focus to its on-now program block. The cell itself never shows focus.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let bestBlock { return [bestBlock] }
        return super.preferredFocusEnvironments
    }

    /// The whole row answers "where am I": the focused row's chip flips to a
    /// WHITE card (the rail's focus language) and its lane brightens — the
    /// previous gray-on-gray bump disappeared at couch distance.
    func setRowHighlighted(_ highlighted: Bool) {
        lane.backgroundColor = highlighted ? UIColor(white: 1, alpha: 0.12)
                                           : UIColor(white: 1, alpha: 0.04)
        chip.backgroundColor = highlighted ? .white : UIColor(white: 0.07, alpha: 1)
        chip.layer.borderColor = highlighted
            ? UIColor.white.cgColor
            : AppTheme.hairline.cgColor
        nameLabel.textColor = highlighted ? .black : UIColor(white: 0.75, alpha: 1)
        // Templated (dark) logos render white normally — on the white chip
        // they'd vanish; flip them to black.
        if logoIsDark {
            logoView.tintColor = highlighted ? .black : .white
        }
    }

    func configure(stream: XtreamStream, cleanName: String, fallbackIcon: URL?,
                   programs: [LiveProgram], windowStart: Date, windowEnd: Date,
                   timeOffset: CGFloat) {
        self.stream = stream

        let nameText = NSMutableAttributedString(string: cleanName)
        if stream.hasArchive {
            nameText.append(NSAttributedString(string: "", attributes: [
                .font: AppTheme.font(12), .foregroundColor: UIColor(white: 0.4, alpha: 1)
            ]))
        }
        nameLabel.attributedText = nameText

        logoTask?.cancel()
        logoView.image = UIImage(systemName: "tv")
        logoView.tintColor = UIColor(white: 0.3, alpha: 1)
        let iconStr = stream.streamIcon ?? ""
        let isGeneric = iconStr.lowercased().contains("/4k.png")
        if let url = isGeneric ? fallbackIcon : URL(string: iconStr) {
            logoTask = Task { [weak self] in
                let img = await ImageLoader.shared.loadImage(from: url)
                guard let self, !Task.isCancelled, let img else { return }
                let (isDark, _) = await ImageLoader.cachedLogoAnalysis(for: img, key: url.absoluteString)
                guard !Task.isCancelled else { return }
                self.logoIsDark = isDark
                self.logoView.image = isDark ? img.withRenderingMode(.alwaysTemplate) : img
                self.logoView.tintColor = isDark ? .white : nil
            }
        }

        blockContent.subviews.forEach { $0.removeFromSuperview() }
        let scale = GuideViewController.scale
        let totalMinutes = CGFloat(windowEnd.timeIntervalSince(windowStart) / 60)
        blockWidth?.constant = totalMinutes * scale

        let rowHeight: CGFloat = 84
        if programs.isEmpty {
            // No guide data: one full-width quiet block that tunes live —
            // titled with the CHANNEL name so the wall stays scannable.
            let block = GuideBlockButton(program: nil, stream: stream, channelName: cleanName)
            block.frame = CGRect(x: 0, y: 0, width: totalMinutes * scale, height: rowHeight)
            wire(block)
            blockContent.addSubview(block)
        } else {
            for program in programs {
                let startMin = CGFloat(max(0, program.start.timeIntervalSince(windowStart) / 60))
                let endMin = CGFloat(min(totalMinutes, program.end.timeIntervalSince(windowStart) / 60))
                guard endMin > startMin else { continue }
                let block = GuideBlockButton(program: program, stream: stream, channelName: cleanName)
                block.frame = CGRect(x: startMin * scale, y: 0,
                                     width: max(40, (endMin - startMin) * scale - 4), height: rowHeight)
                wire(block)
                blockContent.addSubview(block)
            }
        }

        blockScroll.layoutIfNeeded()
        blockScroll.contentOffset = CGPoint(x: timeOffset, y: 0)
        floatTitles(at: timeOffset)
    }

    private func wire(_ block: GuideBlockButton) {
        block.onFocus = { [weak self] program in self?.onBlockFocused?(program?.start, program) }
        block.onSelect = { [weak self] stream, program in self?.onBlockSelected?(stream, program) }
    }

    func setTimeOffset(_ offset: CGFloat) {
        blockScroll.contentOffset = CGPoint(x: offset, y: 0)
        floatTitles(at: offset)
    }

    /// Keeps each block's text readable while its left edge is scrolled
    /// offscreen — the YouTube TV "pinned title" behavior. Without this,
    /// long blocks (and the no-data fallback) showed as blank slabs.
    private func floatTitles(at offset: CGFloat) {
        for case let block as GuideBlockButton in blockContent.subviews {
            block.setTitleInset(max(0, offset - block.frame.minX))
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        logoTask?.cancel()
        blockContent.subviews.forEach { $0.removeFromSuperview() }
        // Recycled cells must not wear a stale highlight — this is why
        // multiple rows used to look "selected" while scrolling.
        setRowHighlighted(false)
    }
}

// MARK: - Program block

private final class GuideBlockButton: UIButton {

    var onFocus: ((LiveProgram?) -> Void)?
    var onSelect: ((XtreamStream, LiveProgram) -> Void)?

    private let program: LiveProgram?
    private let stream: XtreamStream
    private let progressFill = UIView()
    private var titleLeading: NSLayoutConstraint?
    private var timeLeading: NSLayoutConstraint?

    /// True when this block is the row's "on now" landing target.
    var representsOnNow: Bool { program?.isOnNow ?? true }

    init(program: LiveProgram?, stream: XtreamStream, channelName: String) {
        self.program = program
        self.stream = stream
        super.init(frame: .zero)

        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true

        let onNow = program?.isOnNow ?? true
        let isPast = program?.isPast ?? false
        backgroundColor = onNow ? UIColor(white: 0.13, alpha: 1) : UIColor(white: 0.07, alpha: 1)
        layer.borderWidth = 1
        layer.borderColor = AppTheme.hairline.cgColor

        if let program, program.isOnNow {
            // Elapsed shading behind the text — the grid's progress bar.
            progressFill.backgroundColor = AppTheme.accent.withAlphaComponent(0.12)
            addSubview(progressFill)
        }

        let title = UILabel()
        title.text = program?.title ?? channelName
        title.font = AppTheme.font(20, weight: onNow ? .semibold : .medium)
        title.textColor = isPast ? UIColor(white: 0.45, alpha: 1)
            : (onNow ? .white : UIColor(white: 0.6, alpha: 1))
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)

        let time = UILabel()
        if let program {
            let f = XtreamAPI.epgDisplayFormatter
            var text = f.string(from: program.start)
            if isPast && stream.hasArchive { text = "REPLAY · " + text }
            time.text = text
        } else {
            time.text = "Loading guide…"
        }
        time.font = AppTheme.font(16)
        time.textColor = UIColor(white: 0.42, alpha: 1)
        time.translatesAutoresizingMaskIntoConstraints = false
        addSubview(time)

        let titleLead = title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
        let timeLead = time.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
        titleLeading = titleLead
        timeLeading = timeLead
        NSLayoutConstraint.activate([
            titleLead,
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            timeLead,
            time.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4)
        ])

        addTarget(self, action: #selector(tapped), for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setTitleInset(_ inset: CGFloat) {
        titleLeading?.constant = 16 + inset
        timeLeading?.constant = 16 + inset
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let program, program.isOnNow {
            progressFill.frame = CGRect(x: 0, y: 0,
                                        width: bounds.width * CGFloat(program.progress),
                                        height: bounds.height)
        }
    }

    @objc private func tapped() {
        guard let program else {
            onSelect?(stream, LiveProgram(title: "Live", desc: nil, start: Date(), end: Date().addingTimeInterval(60)))
            return
        }
        onSelect?(stream, program)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.backgroundColor = .white
                self.subviews.compactMap { $0 as? UILabel }.forEach { $0.textColor = .black }
                self.progressFill.backgroundColor = AppTheme.accent.withAlphaComponent(0.25)
            } else {
                let onNow = self.program?.isOnNow ?? true
                let isPast = self.program?.isPast ?? false
                self.backgroundColor = onNow ? UIColor(white: 0.13, alpha: 1) : UIColor(white: 0.07, alpha: 1)
                let labels = self.subviews.compactMap { $0 as? UILabel }
                if labels.count >= 2 {
                    labels[0].textColor = isPast ? UIColor(white: 0.45, alpha: 1)
                        : (onNow ? .white : UIColor(white: 0.6, alpha: 1))
                    labels[1].textColor = UIColor(white: 0.42, alpha: 1)
                }
                self.progressFill.backgroundColor = AppTheme.accent.withAlphaComponent(0.12)
            }
        }, completion: nil)

        if isFocused {
            onFocus?(program)
        }
    }
}
