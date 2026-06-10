import UIKit

/// Program-level search results — "find the game", not just the channel.
/// Each row: when · program · channel, and selecting does the smart thing
/// (tune live, Start Over for archived past airings, details for future).
final class LiveSearchResultsViewController: UIViewController {

    private let query: String
    private let hits: [(stream: XtreamStream, program: LiveProgram)]
    private let onPlayLive: (XtreamStream) -> Void
    private let onPlayTimeshift: (XtreamStream, LiveProgram) -> Void

    init(query: String,
         hits: [(XtreamStream, LiveProgram)],
         onPlayLive: @escaping (XtreamStream) -> Void,
         onPlayTimeshift: @escaping (XtreamStream, LiveProgram) -> Void) {
        self.query = query
        self.hits = hits.map { (stream: $0.0, program: $0.1) }
        self.onPlayLive = onPlayLive
        self.onPlayTimeshift = onPlayTimeshift
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.background
        observeBackgroundTheme { [weak self] color in self?.view.backgroundColor = color }

        let title = UILabel()
        title.text = "Programs matching “\(query)”"
        title.font = AppTheme.font(44, weight: .bold)
        title.textColor = .white
        title.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)

        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        if hits.isEmpty {
            let empty = UILabel()
            empty.text = "No programs found. Guide data may still be loading — try again in a minute."
            empty.font = AppTheme.font(24)
            empty.textColor = UIColor(white: 0.5, alpha: 1)
            empty.numberOfLines = 0
            stack.addArrangedSubview(empty)
        }
        for hit in hits.prefix(40) {
            stack.addArrangedSubview(makeRow(hit))
        }

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 68),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),

            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 36),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -80),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Layout.screenPadding),
            stack.widthAnchor.constraint(equalToConstant: 1400)
        ])
    }

    private func makeRow(_ hit: (stream: XtreamStream, program: LiveProgram)) -> UIButton {
        var config = UIButton.Configuration.plain()
        let f = XtreamAPI.epgDisplayFormatter
        let program = hit.program

        let when: String
        let badge: String
        if program.isOnNow {
            badge = "● ON NOW"
            when = "\(f.string(from: program.start)) – \(f.string(from: program.end))"
        } else if program.isPast {
            badge = hit.stream.hasArchive ? "⏱ CATCH UP" : "ENDED"
            when = Self.dayTime(program.start)
        } else {
            badge = "UPCOMING"
            when = Self.dayTime(program.start)
        }

        let text = NSMutableAttributedString(string: "\(badge)   ", attributes: [
            .font: AppTheme.font(15, weight: .bold),
            .foregroundColor: program.isOnNow ? AppTheme.liveRed : UIColor(white: 0.45, alpha: 1),
            .kern: 1.2
        ])
        text.append(NSAttributedString(string: program.title, attributes: [
            .font: AppTheme.font(26, weight: .semibold),
            .foregroundColor: UIColor.white
        ]))
        text.append(NSAttributedString(string: "   \(ChannelNames.clean(hit.stream.name)) · \(when)", attributes: [
            .font: AppTheme.font(20),
            .foregroundColor: UIColor(white: 0.5, alpha: 1)
        ]))
        config.attributedTitle = AttributedString(text)
        config.background.backgroundColor = UIColor(white: 0.07, alpha: 1)
        config.background.cornerRadius = 14
        config.contentInsets = NSDirectionalEdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24)

        let button = UIButton(configuration: config)
        button.contentHorizontalAlignment = .left
        button.configurationUpdateHandler = { btn in
            guard var config = btn.configuration else { return }
            config.background.backgroundColor = btn.isFocused ? UIColor(white: 0.16, alpha: 1)
                                                              : UIColor(white: 0.07, alpha: 1)
            btn.configuration = config
            btn.transform = btn.isFocused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if program.isOnNow {
                self.onPlayLive(hit.stream)
            } else if program.isPast, hit.stream.hasArchive {
                self.onPlayTimeshift(hit.stream, program)
            } else {
                self.onPlayLive(hit.stream)
            }
        }, for: .primaryActionTriggered)
        return button
    }

    private static func dayTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mma"
        f.amSymbol = "am"; f.pmSymbol = "pm"
        return f.string(from: date)
    }
}
