import UIKit

/// Full DVR manager: every recording with its state, newest first.
/// Select plays what is playable and manages the rest; the page keeps
/// itself fresh through .dvrChanged.
final class DVRViewController: UIViewController {

    private let onPlay: (DVRRecording) -> Void
    private let stack = UIStackView()
    private var observer: NSObjectProtocol?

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

            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 32),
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
        let recordings = DVRStore.all()
        guard !recordings.isEmpty else {
            let empty = UILabel()
            empty.text = "No recordings yet. Record from the Guide, a channel's menu, or the Record button in the player."
            empty.font = AppTheme.font(24)
            empty.textColor = UIColor(white: 0.5, alpha: 1)
            empty.numberOfLines = 0
            stack.addArrangedSubview(empty)
            return
        }
        for rec in recordings {
            stack.addArrangedSubview(row(for: rec))
        }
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
