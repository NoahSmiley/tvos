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
    private let nowLine = UIView()
    private var masterOffset: CGFloat = 90 * GuideViewController.scale
    private var nowLineTimer: Timer?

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
        layout.minimumLineSpacing = 14
        layout.itemSize = CGSize(width: 1920 - Layout.screenPadding - 40, height: 96)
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
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        rulerScroll.contentOffset = CGPoint(x: masterOffset, y: 0)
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
            rulerScroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 140),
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
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 60, right: 0)
        collectionView.register(GuideRowCell.self, forCellWithReuseIdentifier: GuideRowCell.reuseId)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor, constant: 180),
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
        nowLine.frame = CGRect(x: x, y: 174, width: 2, height: view.bounds.height - 174)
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
        cell.onBlockFocused = { [weak self] start in self?.focusMoved(toBlockAt: start) }
        cell.onBlockSelected = { [weak self] stream, program in self?.blockSelected(stream: stream, program: program) }
        return cell
    }
}

// MARK: - Row cell

/// One channel's strip: fixed chip (logo, name, archive clock) + program
/// blocks on the shared timeline.
private final class GuideRowCell: UICollectionViewCell {

    static let reuseId = "GuideRowCell"

    var onBlockFocused: ((Date) -> Void)?
    var onBlockSelected: ((XtreamStream, LiveProgram) -> Void)?

    private let chip = UIView()
    private let logoView = UIImageView()
    private let nameLabel = UILabel()
    private let blockScroll = UIScrollView()
    private let blockContent = UIView()
    private var blockWidth: NSLayoutConstraint?
    private var logoTask: Task<Void, Never>?
    private var stream: XtreamStream?

    override init(frame: CGRect) {
        super.init(frame: frame)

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

        blockScroll.isUserInteractionEnabled = false
        blockScroll.clipsToBounds = true
        blockScroll.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(blockScroll)
        blockContent.translatesAutoresizingMaskIntoConstraints = false
        blockScroll.addSubview(blockContent)

        let bw = blockContent.widthAnchor.constraint(equalToConstant: 0)
        blockWidth = bw

        NSLayoutConstraint.activate([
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

    func configure(stream: XtreamStream, cleanName: String, fallbackIcon: URL?,
                   programs: [LiveProgram], windowStart: Date, windowEnd: Date,
                   timeOffset: CGFloat) {
        self.stream = stream

        let nameText = NSMutableAttributedString(string: cleanName)
        if stream.hasArchive {
            nameText.append(NSAttributedString(string: "  ⏱", attributes: [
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
                self.logoView.image = isDark ? img.withRenderingMode(.alwaysTemplate) : img
                self.logoView.tintColor = isDark ? .white : nil
            }
        }

        blockContent.subviews.forEach { $0.removeFromSuperview() }
        let scale = GuideViewController.scale
        let totalMinutes = CGFloat(windowEnd.timeIntervalSince(windowStart) / 60)
        blockWidth?.constant = totalMinutes * scale

        let rowHeight: CGFloat = 96
        if programs.isEmpty {
            // No guide data: one full-width quiet block that tunes live.
            let block = GuideBlockButton(program: nil, stream: stream)
            block.frame = CGRect(x: 0, y: 0, width: totalMinutes * scale, height: rowHeight)
            wire(block)
            blockContent.addSubview(block)
        } else {
            for program in programs {
                let startMin = CGFloat(max(0, program.start.timeIntervalSince(windowStart) / 60))
                let endMin = CGFloat(min(totalMinutes, program.end.timeIntervalSince(windowStart) / 60))
                guard endMin > startMin else { continue }
                let block = GuideBlockButton(program: program, stream: stream)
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
        block.onFocus = { [weak self] start in self?.onBlockFocused?(start) }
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
    }
}

// MARK: - Program block

private final class GuideBlockButton: UIButton {

    var onFocus: ((Date) -> Void)?
    var onSelect: ((XtreamStream, LiveProgram) -> Void)?

    private let program: LiveProgram?
    private let stream: XtreamStream
    private let progressFill = UIView()
    private var titleLeading: NSLayoutConstraint?
    private var timeLeading: NSLayoutConstraint?

    init(program: LiveProgram?, stream: XtreamStream) {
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
        title.text = program?.title ?? "Live programming"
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
            if isPast && stream.hasArchive { text = "⏱ " + text }
            time.text = text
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
            title.topAnchor.constraint(equalTo: topAnchor, constant: 18),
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

        if isFocused, let program {
            onFocus?(program.start)
        }
    }
}
