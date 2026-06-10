import UIKit
import AVFoundation

final class SettingsViewController: UIViewController {

    private let stackView = UIStackView()
    private let statusLabel = UILabel()
    private var qualityValueLabel: UILabel?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupUI()
    }

    private func setupUI() {
        let titleLabel = UILabel()
        titleLabel.text = "Settings"
        titleLabel.font = AppTheme.font(54, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        stackView.axis = .vertical
        stackView.spacing = 24
        stackView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stackView)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 68),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            stackView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 40),
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            stackView.widthAnchor.constraint(equalToConstant: 700)
        ])

        // Jellyfin Section
        let jfHost = JellyfinAPI.shared.serverURL?.host ?? "Not configured"
        let jfUser = PrimeConfig.shared.jellyfinUsername.isEmpty
            ? "Not configured"
            : PrimeConfig.shared.jellyfinUsername
        addSectionHeader("Jellyfin Server")
        addInfoRow("Server", value: jfHost)
        addInfoRow("User", value: jfUser)
        addInfoRow("Status", value: JellyfinAPI.shared.isAuthenticated ? "Connected" : "Not Connected",
                    color: JellyfinAPI.shared.isAuthenticated
                        ? AppTheme.statusOk
                        : AppTheme.error)
        addInfoRow("LAN", value: JellyfinAPI.shared.lanIsReachable ? "Reachable" : "Remote only",
                    color: JellyfinAPI.shared.lanIsReachable
                        ? AppTheme.statusOk
                        : UIColor(white: 0.5, alpha: 1))

        if !JellyfinAPI.shared.isAuthenticated {
            let reconnectButton = UIButton(type: .system)
            reconnectButton.setTitle("Reconnect", for: .normal)
            reconnectButton.titleLabel?.font = AppTheme.font(28, weight: .bold)
            reconnectButton.tintColor = .white
            reconnectButton.backgroundColor = AppTheme.textActive
            reconnectButton.layer.cornerRadius = 14
            reconnectButton.addTarget(self, action: #selector(reconnectTapped), for: .primaryActionTriggered)
            reconnectButton.heightAnchor.constraint(equalToConstant: 64).isActive = true
            stackView.addArrangedSubview(reconnectButton)
        }

        // Spacer
        let spacer1 = UIView()
        spacer1.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stackView.addArrangedSubview(spacer1)

        // Playback Section
        addSectionHeader("Playback")

        addInfoRow("Local Network", value: "Full 4K (no transcode)",
                   color: AppTheme.statusOk)

        let quality = RemoteStreamQuality.current
        var qualityConfig = UIButton.Configuration.plain()
        qualityConfig.title = "  Remote Quality: \(quality.title)"
        qualityConfig.baseForegroundColor = .white
        qualityConfig.background.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        qualityConfig.background.cornerRadius = 14
        qualityConfig.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        qualityConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(26, weight: .semibold)
            return attr
        }
        let qualityButton = UIButton(configuration: qualityConfig)
        qualityButton.contentHorizontalAlignment = .left
        qualityButton.addTarget(self, action: #selector(qualityTapped), for: .primaryActionTriggered)
        stackView.addArrangedSubview(qualityButton)

        let qualityDesc = UILabel()
        qualityDesc.text = quality.subtitle
        qualityDesc.font = AppTheme.font(20)
        qualityDesc.textColor = UIColor(white: 0.5, alpha: 1)
        qualityDesc.numberOfLines = 0
        stackView.addArrangedSubview(qualityDesc)
        qualityValueLabel = qualityDesc

        // Spacer
        let spacer2 = UIView()
        spacer2.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stackView.addArrangedSubview(spacer2)

        // Appearance Section
        addSectionHeader("Appearance")

        let theme = BackgroundTheme.current
        var themeConfig = UIButton.Configuration.plain()
        themeConfig.title = "  Background: \(theme.title)"
        themeConfig.baseForegroundColor = .white
        themeConfig.background.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        themeConfig.background.cornerRadius = 14
        themeConfig.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        themeConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(26, weight: .semibold)
            return attr
        }
        let themeButton = UIButton(configuration: themeConfig)
        themeButton.contentHorizontalAlignment = .left
        themeButton.addTarget(self, action: #selector(themeTapped), for: .primaryActionTriggered)
        stackView.addArrangedSubview(themeButton)

        let themeDesc = UILabel()
        themeDesc.text = "Pick a shade for the app background. Applies immediately."
        themeDesc.font = AppTheme.font(20)
        themeDesc.textColor = UIColor(white: 0.5, alpha: 1)
        themeDesc.numberOfLines = 0
        stackView.addArrangedSubview(themeDesc)

        // Navigation sound
        let sound = NavSound.current
        var soundConfig = UIButton.Configuration.plain()
        soundConfig.title = "  Navigation Sound: \(sound.title)"
        soundConfig.baseForegroundColor = .white
        soundConfig.background.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        soundConfig.background.cornerRadius = 14
        soundConfig.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        soundConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(26, weight: .semibold)
            return attr
        }
        let soundBtn = UIButton(configuration: soundConfig)
        soundBtn.contentHorizontalAlignment = .left
        soundBtn.addTarget(self, action: #selector(soundTapped), for: .primaryActionTriggered)
        stackView.addArrangedSubview(soundBtn)
        soundButton = soundBtn

        let soundDesc = UILabel()
        soundDesc.text = "The click played as you move around the app. Each option previews when selected."
        soundDesc.font = AppTheme.font(20)
        soundDesc.textColor = UIColor(white: 0.5, alpha: 1)
        soundDesc.numberOfLines = 0
        stackView.addArrangedSubview(soundDesc)

        // Spacer
        let spacer3 = UIView()
        spacer3.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stackView.addArrangedSubview(spacer3)

        // IPTV Section
        let xtHost = URL(string: PrimeConfig.shared.xtreamServerURL)?.host
            ?? PrimeConfig.shared.xtreamServerURL
        let xtUser = PrimeConfig.shared.xtreamUsername.isEmpty
            ? "Not configured"
            : PrimeConfig.shared.xtreamUsername
        addSectionHeader("IPTV (Xtream)")
        addInfoRow("Server", value: xtHost.isEmpty ? "Not configured" : xtHost)
        addInfoRow("Username", value: xtUser)
        addInfoRow("Status",
                   value: PrimeConfig.shared.isXtreamConfigured ? "Active" : "Inactive",
                   color: PrimeConfig.shared.isXtreamConfigured ? AppTheme.statusOk : AppTheme.error)
    }

    private func addSectionHeader(_ title: String) {
        let label = UILabel()
        label.text = title
        label.font = AppTheme.font(32, weight: .bold)
        label.textColor = AppTheme.textActive
        stackView.addArrangedSubview(label)
    }

    private func addInfoRow(_ label: String, value: String, color: UIColor = .white) {
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fill

        let keyLabel = UILabel()
        keyLabel.text = label
        keyLabel.font = AppTheme.font(26, weight: .medium)
        keyLabel.textColor = .gray
        keyLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.font = AppTheme.font(26, weight: .semibold)
        valueLabel.textColor = color
        valueLabel.textAlignment = .right

        row.addArrangedSubview(keyLabel)
        row.addArrangedSubview(valueLabel)
        row.heightAnchor.constraint(equalToConstant: 44).isActive = true
        stackView.addArrangedSubview(row)
    }

    private weak var soundButton: UIButton?
    private var previewPlayer: AVAudioPlayer?

    @objc private func soundTapped() {
        let alert = UIAlertController(
            title: "Navigation Sound",
            message: "Played on every focus move.",
            preferredStyle: .actionSheet
        )
        for sound in NavSound.allCases {
            let isCurrent = sound == NavSound.current
            let title = isCurrent ? "✓ \(sound.title) — \(sound.subtitle)" : "\(sound.title) — \(sound.subtitle)"
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                sound.save()
                self?.soundButton?.configuration?.title = "  Navigation Sound: \(sound.title)"
                self?.preview(sound)
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    /// Audition the pick immediately — choosing a sound you can't hear is
    /// guesswork.
    private func preview(_ sound: NavSound) {
        guard let file = sound.fileName, sound != .off,
              let url = Bundle.main.url(forResource: file, withExtension: "wav",
                                        subdirectory: "Sounds") else { return }
        previewPlayer = try? AVAudioPlayer(contentsOf: url)
        previewPlayer?.play()
    }

    @objc private func qualityTapped() {
        let alert = UIAlertController(title: "Remote Streaming Quality", message: "Local network always streams at full 4K quality. This setting controls quality when streaming outside your home.", preferredStyle: .actionSheet)

        for quality in RemoteStreamQuality.allCases {
            let isCurrent = quality == RemoteStreamQuality.current
            let title = isCurrent ? "\(quality.title)  ✓" : quality.title
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                quality.save()
                self?.stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
                self?.setupUI()
            })
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func themeTapped() {
        let alert = UIAlertController(
            title: "Background Color",
            message: "Pick a shade. The change applies right away across the app.",
            preferredStyle: .actionSheet
        )

        for theme in BackgroundTheme.allCases {
            let isCurrent = theme == BackgroundTheme.current
            let title = isCurrent ? "\(theme.title)  ✓" : "\(theme.title)  \(theme.hex)"
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                theme.save()
                self?.stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
                self?.setupUI()
            })
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func reconnectTapped() {
        Task {
            await JellyfinAPI.shared.autoLogin()
            // Rebuild UI
            stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
            setupUI()
        }
    }
}
