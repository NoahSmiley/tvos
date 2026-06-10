import UIKit

final class SurfChannelCard: UIButton {

    var onSelect: (() -> Void)?

    private let programLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidth: NSLayoutConstraint?

    init(stream: XtreamStream, name: String, isCurrent: Bool) {
        super.init(frame: .zero)

        backgroundColor = isCurrent ? UIColor.white.withAlphaComponent(0.2) : UIColor(white: 0.15, alpha: 1)
        layer.cornerRadius = 10
        clipsToBounds = true

        if isCurrent {
            layer.borderWidth = 2
            layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
        }

        let logo = UIImageView()
        logo.contentMode = .scaleAspectFit
        logo.tintColor = UIColor(white: 0.4, alpha: 1)
        logo.image = UIImage(systemName: "tv")
        logo.translatesAutoresizingMaskIntoConstraints = false
        addSubview(logo)

        let label = UILabel()
        label.text = name
        label.font = .systemFont(ofSize: 17, weight: isCurrent ? .bold : .medium)
        label.textColor = isCurrent ? .white : UIColor(white: 0.7, alpha: 1)
        label.numberOfLines = 1
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        // What's airing — the mini guide answers "what's on" without tuning.
        programLabel.font = .systemFont(ofSize: 14, weight: .regular)
        programLabel.textColor = UIColor(white: 0.55, alpha: 1)
        programLabel.numberOfLines = 1
        programLabel.textAlignment = .center
        programLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(programLabel)

        progressTrack.backgroundColor = UIColor(white: 1, alpha: 0.14)
        progressTrack.isHidden = true
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progressTrack)
        progressFill.backgroundColor = AppTheme.accent
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)
        let pw = progressFill.widthAnchor.constraint(equalToConstant: 0)
        progressWidth = pw

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 190),
            heightAnchor.constraint(equalToConstant: 110),

            logo.centerXAnchor.constraint(equalTo: centerXAnchor),
            logo.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            logo.widthAnchor.constraint(equalToConstant: 32),
            logo.heightAnchor.constraint(equalToConstant: 32),

            label.topAnchor.constraint(equalTo: logo.bottomAnchor, constant: 4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            programLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
            programLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            programLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            progressTrack.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: bottomAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 3),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            pw
        ])

        if let iconStr = stream.streamIcon, let iconURL = URL(string: iconStr) {
            Task {
                let image = await ImageLoader.shared.loadImage(from: iconURL)
                if let image {
                    logo.image = image
                    logo.tintColor = nil
                }
            }
        }

        addTarget(self, action: #selector(tapped), for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setProgram(_ program: LiveProgram?) {
        guard let program else {
            programLabel.text = nil
            progressTrack.isHidden = true
            return
        }
        programLabel.text = program.title
        progressTrack.isHidden = false
        progressWidth?.constant = 190 * CGFloat(program.progress)
    }

    @objc private func tapped() { onSelect?() }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        coordinator.addCoordinatedAnimations({
            if self.isFocused {
                self.transform = CGAffineTransform(scaleX: 1.1, y: 1.1)
                self.backgroundColor = UIColor.white.withAlphaComponent(0.25)
            } else {
                self.transform = .identity
                self.backgroundColor = self.layer.borderWidth > 0
                    ? UIColor.white.withAlphaComponent(0.2)
                    : UIColor(white: 0.15, alpha: 1)
            }
        }, completion: nil)
    }
}
