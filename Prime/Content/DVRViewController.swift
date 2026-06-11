import UIKit

/// Full DVR manager: every recording with its state, newest first.
/// Select plays what is playable and manages the rest; the page keeps
/// itself fresh through .dvrChanged.
final class DVRViewController: UIViewController {

    private let onPlay: (DVRRecording) -> Void
    private let stack = UIStackView()
    private var observer: NSObjectProtocol?

    private enum Filter: String, CaseIterable {
        case all = "All"
        case ready = "Ready"
        case scheduled = "Scheduled"
        case expired = "Expired"
    }
    private var filter: Filter = .all
    private var filterButtons: [Filter: FocusableButton] = [:]

    init(onPlay: @escaping (DVRRecording) -> Void) {
        self.onPlay = onPlay
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.background
        observeBackgroundTheme { [weak self] color in self?.view.backgroundColor = color }

        let title = UILabel()
        title.text = "DVR"
        title.font = AppTheme.font(44, weight: .bold)
        title.textColor = .white
        title.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)

        let hint = UILabel()
        hint.text = "Recordings stream from your provider's catch-up archive — nothing is stored, and each channel keeps about a week."
        hint.font = AppTheme.font(20)
        hint.textColor = UIColor(white: 0.45, alpha: 1)
        hint.numberOfLines = 0
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)

        let filters = UIStackView()
        filters.axis = .horizontal
        filters.spacing = 14
        filters.translatesAutoresizingMaskIntoConstraints = false
        for option in Filter.allCases {
            let button = FocusableButton()
            button.style(title: option.rawValue, icon: "line.3.horizontal.decrease", isPrimary: option == filter)
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.filter = option
                for (key, btn) in self.filterButtons {
                    btn.style(title: key.rawValue, icon: "line.3.horizontal.decrease", isPrimary: key == option)
                }
                self.rebuild()
            }, for: .primaryActionTriggered)
            filterButtons[option] = button
            filters.addArrangedSubview(button)
        }
        view.addSubview(filters)

        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 68),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),

            hint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            hint.widthAnchor.constraint(equalToConstant: 1100),

            filters.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 24),
            filters.leadingAnchor.constraint(equalTo: title.leadingAnchor),

            scroll.topAnchor.constraint(equalTo: filters.bottomAnchor, constant: 28),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -80),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Layout.screenPadding),
            stack.widthAnchor.constraint(equalToConstant: 1400)
        ])

        rebuild()
        observer = NotificationCenter.default.addObserver(
            forName: .dvrChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.rebuild() }
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let all = DVRStore.all()
        guard !all.isEmpty else {
            let empty = UILabel()
            empty.text = "No recordings yet. Record from the Guide, a channel's menu, or the Record button in the player."
            empty.font = AppTheme.font(24)
            empty.textColor = UIColor(white: 0.5, alpha: 1)
            empty.numberOfLines = 0
            stack.addArrangedSubview(empty)
            return
        }

        // Fixed section order: what's happening now leads.
        let sections: [(String, [DVRRecording])] = [
            ("RECORDING NOW", all.filter { $0.state == .recording }),
            ("READY TO WATCH", all.filter { $0.state == .available }),
            ("SCHEDULED", all.filter { $0.state == .scheduled }),
            ("EXPIRED", all.filter { $0.state == .expired })
        ].filter { name, recs in
            guard !recs.isEmpty else { return false }
            switch filter {
            case .all: return true
            case .ready: return name == "READY TO WATCH" || name == "RECORDING NOW"
            case .scheduled: return name == "SCHEDULED"
            case .expired: return name == "EXPIRED"
            }
        }

        for (name, recs) in sections {
            let header = UILabel()
            header.attributedText = NSAttributedString(string: name, attributes: [
                .font: AppTheme.font(17, weight: .bold),
                .foregroundColor: UIColor(white: 0.45, alpha: 1),
                .kern: 2.0
            ])
            stack.addArrangedSubview(header)
            stack.setCustomSpacing(12, after: header)

            // Series grouping: recordings sharing a title collapse to one
            // row; selecting it lists the individual airings.
            var seenTitles: [String: [DVRRecording]] = [:]
            var order: [String] = []
            for rec in recs {
                if seenTitles[rec.title] == nil { order.append(rec.title) }
                seenTitles[rec.title, default: []].append(rec)
            }
            for titleKey in order {
                let group = seenTitles[titleKey] ?? []
                if group.count == 1, let rec = group.first {
                    stack.addArrangedSubview(row(for: rec))
                } else {
                    stack.addArrangedSubview(groupRow(title: titleKey, recordings: group))
                }
            }
            if let last = stack.arrangedSubviews.last {
                stack.setCustomSpacing(32, after: last)
            }
        }
    }

    /// One row standing in for several airings of the same title.
    private func groupRow(title: String, recordings: [DVRRecording]) -> UIButton {
        var config = UIButton.Configuration.plain()
        let text = NSMutableAttributedString(string: "\(recordings.count) AIRINGS   ", attributes: [
            .font: AppTheme.font(15, weight: .bold),
            .foregroundColor: AppTheme.accent,
            .kern: 1.2
        ])
        text.append(NSAttributedString(string: title, attributes: [
            .font: AppTheme.font(26, weight: .semibold),
            .foregroundColor: UIColor.white
        ]))
        text.append(NSAttributedString(string: "   \(recordings.first?.channelName ?? "")", attributes: [
            .font: AppTheme.font(20),
            .foregroundColor: UIColor(white: 0.5, alpha: 1)
        ]))
        let focusedText = NSMutableAttributedString(attributedString: text)
        focusedText.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: focusedText.length)) { value, range, _ in
            if let color = value as? UIColor, color == .white {
                focusedText.addAttribute(.foregroundColor, value: UIColor.black, range: range)
            } else if let color = value as? UIColor, (color.cgColor.components?.first ?? 0) > 0.4, color != AppTheme.accent {
                focusedText.addAttribute(.foregroundColor, value: UIColor(white: 0.35, alpha: 1), range: range)
            }
        }
        config.attributedTitle = AttributedString(text)
        config.background.backgroundColor = UIColor(white: 0.07, alpha: 1)
        config.background.cornerRadius = 14
        config.contentInsets = NSDirectionalEdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24)
        let button = UIButton(configuration: config)
        button.contentHorizontalAlignment = .left
        button.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            c.attributedTitle = AttributedString(btn.isFocused ? focusedText : text)
            c.background.backgroundColor = btn.isFocused ? .white : UIColor(white: 0.07, alpha: 1)
            btn.configuration = c
            btn.transform = btn.isFocused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let f = DateFormatter()
            f.dateFormat = "EEE MMM d · h:mm a"
            var actions: [PrimeActionSheet.Action] = recordings.prefix(8).map { rec in
                .init("\(f.string(from: rec.start)) · \(rec.stateLabel)") { [weak self] in
                    self?.rowSelected(rec)
                }
            }
            actions.append(.init("Cancel", style: .muted))
            self.presentPrimeSheet(title: title,
                                   message: "\(recordings.count) recorded airings",
                                   actions: actions)
        }, for: .primaryActionTriggered)
        return button
    }

    private func row(for rec: DVRRecording) -> UIButton {
        var config = UIButton.Configuration.plain()
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d · h:mm a"

        let stateColor: UIColor
        switch rec.state {
        case .available: stateColor = UIColor(red: 0.22, green: 0.82, blue: 0.46, alpha: 1)
        case .recording: stateColor = AppTheme.liveRed
        case .scheduled: stateColor = AppTheme.accent
        case .expired: stateColor = UIColor(white: 0.4, alpha: 1)
        }

        let text = NSMutableAttributedString(string: "\(rec.stateLabel)   ", attributes: [
            .font: AppTheme.font(15, weight: .bold),
            .foregroundColor: stateColor,
            .kern: 1.2
        ])
        text.append(NSAttributedString(string: rec.title, attributes: [
            .font: AppTheme.font(26, weight: .semibold),
            .foregroundColor: rec.state == .expired ? UIColor(white: 0.5, alpha: 1) : UIColor.white
        ]))
        text.append(NSAttributedString(string: "   \(rec.channelName) · \(f.string(from: rec.start))", attributes: [
            .font: AppTheme.font(20),
            .foregroundColor: UIColor(white: 0.5, alpha: 1)
        ]))
        // Focused = white pill, so every color flips dark for contrast.
        let focusedText = NSMutableAttributedString(string: "\(rec.stateLabel)   ", attributes: [
            .font: AppTheme.font(15, weight: .bold),
            .foregroundColor: stateColor,
            .kern: 1.2
        ])
        focusedText.append(NSAttributedString(string: rec.title, attributes: [
            .font: AppTheme.font(26, weight: .semibold),
            .foregroundColor: UIColor.black
        ]))
        focusedText.append(NSAttributedString(string: "   \(rec.channelName) · \(f.string(from: rec.start))", attributes: [
            .font: AppTheme.font(20),
            .foregroundColor: UIColor(white: 0.35, alpha: 1)
        ]))

        config.attributedTitle = AttributedString(text)
        config.background.backgroundColor = UIColor(white: 0.07, alpha: 1)
        config.background.cornerRadius = 14
        config.contentInsets = NSDirectionalEdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24)

        let button = UIButton(configuration: config)
        button.contentHorizontalAlignment = .left
        button.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            c.attributedTitle = AttributedString(btn.isFocused ? focusedText : text)
            c.background.backgroundColor = btn.isFocused ? .white : UIColor(white: 0.07, alpha: 1)
            btn.configuration = c
            btn.transform = btn.isFocused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
        button.addAction(UIAction { [weak self] _ in
            self?.rowSelected(rec)
        }, for: .primaryActionTriggered)
        return button
    }

    private func rowSelected(_ rec: DVRRecording) {
        var actions: [PrimeActionSheet.Action] = []
        if rec.state == .available || rec.state == .recording {
            actions.append(.init(rec.state == .recording ? "Watch from Start" : "Play") { [weak self] in
                self?.onPlay(rec)
            })
        }
        actions.append(.init("Delete Recording", style: .destructive) { DVRStore.remove(rec) })
        actions.append(.init("Cancel", style: .muted))
        presentPrimeSheet(title: rec.title,
                          message: "\(rec.channelName) · \(rec.stateLabel)",
                          actions: actions)
    }
}
