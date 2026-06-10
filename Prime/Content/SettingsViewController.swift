import UIKit

final class SettingsViewController: UIViewController {

    /// Left column — interactive settings (Playback, Appearance).
    private let stackView = UIStackView()
    /// Right column — read-only connection status (Jellyfin, IPTV).
    private let infoStack = UIStackView()
    private var qualityValueLabel: UILabel?
    private weak var soundButton: UIButton?

    private var accountInfo: XtreamAPI.AccountInfo?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupLayout()
        buildRows()

        Task { [weak self] in
            guard let info = await XtreamAPI.shared.fetchAccountInfo() else { return }
            self?.accountInfo = info
            self?.buildRows()
        }
    }

    private func setupLayout() {
        let titleLabel = UILabel()
        titleLabel.text = "Settings"
        titleLabel.font = AppTheme.font(54, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        for stack in [stackView, infoStack] {
            stack.axis = .vertical
            stack.spacing = 24
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stack)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 68),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),

            stackView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 40),
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Layout.screenPadding),
            stackView.widthAnchor.constraint(equalToConstant: 700),

            infoStack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 40),
            infoStack.leadingAnchor.constraint(equalTo: stackView.trailingAnchor, constant: 110),
            infoStack.widthAnchor.constraint(equalToConstant: 620)
        ])
    }

    /// (Re)populates both columns. Settings used to be one tall stack that
    /// quietly grew past the bottom of the screen — rows after ~1080pt
    /// rendered, but off the visible area, with no way to scroll to them.
    /// Two columns keep every row on screen: controls left, status right.
    private func buildRows() {
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        infoStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        // ── Left column: things you can change ──

        addSectionHeader("Playback", to: stackView)

        addInfoRow("Local Network", value: "Full 4K (no transcode)",
                   color: AppTheme.statusOk, to: stackView)

        let quality = RemoteStreamQuality.current
        let qualityButton = makeSettingButton(title: "  Remote Quality: \(quality.title)",
                                              action: #selector(qualityTapped))
        stackView.addArrangedSubview(qualityButton)

        let qualityDesc = makeDescription(quality.subtitle)
        stackView.addArrangedSubview(qualityDesc)
        qualityValueLabel = qualityDesc

        addSpacer(to: stackView)

        addSectionHeader("Appearance", to: stackView)

        let theme = BackgroundTheme.current
        let themeButton = makeSettingButton(title: "  Background: \(theme.title)",
                                            action: #selector(themeTapped))
        stackView.addArrangedSubview(themeButton)
        stackView.addArrangedSubview(makeDescription("Pick a shade for the app background. Applies immediately."))

        let sound = NavSound.current
        let soundBtn = makeSettingButton(title: "  Navigation Sound: \(sound.title)",
                                         action: #selector(soundTapped))
        stackView.addArrangedSubview(soundBtn)
        soundButton = soundBtn
        stackView.addArrangedSubview(makeDescription("The click played as you move around the app. Each option previews when selected."))

        // ── Right column: connection status ──

        let jfHost = JellyfinAPI.shared.serverURL?.host ?? "Not configured"
        let jfUser = PrimeConfig.shared.jellyfinUsername.isEmpty
            ? "Not configured"
            : PrimeConfig.shared.jellyfinUsername
        addSectionHeader("Jellyfin Server", to: infoStack)
        addInfoRow("Server", value: jfHost, to: infoStack)
        addInfoRow("User", value: jfUser, to: infoStack)
        addInfoRow("Status", value: JellyfinAPI.shared.isAuthenticated ? "Connected" : "Not Connected",
                   color: JellyfinAPI.shared.isAuthenticated
                       ? AppTheme.statusOk
                       : AppTheme.error,
                   to: infoStack)
        addInfoRow("LAN", value: JellyfinAPI.shared.lanIsReachable ? "Reachable" : "Remote only",
                   color: JellyfinAPI.shared.lanIsReachable
                       ? AppTheme.statusOk
                       : UIColor(white: 0.5, alpha: 1),
                   to: infoStack)

        if !JellyfinAPI.shared.isAuthenticated {
            let reconnectButton = UIButton(type: .system)
            reconnectButton.setTitle("Reconnect", for: .normal)
            reconnectButton.titleLabel?.font = AppTheme.font(28, weight: .bold)
            reconnectButton.tintColor = .white
            reconnectButton.backgroundColor = AppTheme.textActive
            reconnectButton.layer.cornerRadius = 14
            reconnectButton.addTarget(self, action: #selector(reconnectTapped), for: .primaryActionTriggered)
            reconnectButton.heightAnchor.constraint(equalToConstant: 64).isActive = true
            infoStack.addArrangedSubview(reconnectButton)
        }

        addSpacer(to: infoStack)

        let xtHost = URL(string: PrimeConfig.shared.xtreamServerURL)?.host
            ?? PrimeConfig.shared.xtreamServerURL
        let xtUser = PrimeConfig.shared.xtreamUsername.isEmpty
            ? "Not configured"
            : PrimeConfig.shared.xtreamUsername
        addSectionHeader("IPTV (Xtream)", to: infoStack)
        addInfoRow("Server", value: xtHost.isEmpty ? "Not configured" : xtHost, to: infoStack)
        addInfoRow("Username", value: xtUser, to: infoStack)
        addInfoRow("Status",
                   value: PrimeConfig.shared.isXtreamConfigured ? "Active" : "Inactive",
                   color: PrimeConfig.shared.isXtreamConfigured ? AppTheme.statusOk : AppTheme.error,
                   to: infoStack)
        if let info = accountInfo {
            if let expires = info.expires {
                let f = DateFormatter()
                f.dateStyle = .medium
                addInfoRow("Expires", value: f.string(from: expires), to: infoStack)
            }
            if let max = info.maxConnections {
                addInfoRow("Connections", value: "\(info.activeConnections ?? 0) of \(max) in use",
                           to: infoStack)
            }
        }

        addSpacer(to: infoStack)

        // Answers "is the new build actually on this box?" at a glance.
        addSectionHeader("About", to: infoStack)
        addInfoRow("Version", value: Self.versionString, to: infoStack)
        addInfoRow("Built", value: Self.buildDateString, to: infoStack)
    }

    private static var versionString: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    /// The executable's modification date IS the compile time.
    private static var buildDateString: String {
        guard let url = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else { return "Unknown" }
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        return f.string(from: date)
    }

    private func makeSettingButton(title: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.baseForegroundColor = .white
        config.background.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        config.background.cornerRadius = 14
        config.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var attr = attr
            attr.font = AppTheme.font(26, weight: .semibold)
            return attr
        }
        let button = UIButton(configuration: config)
        button.contentHorizontalAlignment = .left
        button.addTarget(self, action: action, for: .primaryActionTriggered)
        return button
    }

    private func makeDescription(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = AppTheme.font(20)
        label.textColor = UIColor(white: 0.5, alpha: 1)
        label.numberOfLines = 0
        return label
    }

    private func addSpacer(to stack: UIStackView) {
        let spacer = UIView()
        spacer.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stack.addArrangedSubview(spacer)
    }

    private func addSectionHeader(_ title: String, to stack: UIStackView) {
        let label = UILabel()
        label.text = title
        label.font = AppTheme.font(32, weight: .bold)
        label.textColor = AppTheme.textActive
        stack.addArrangedSubview(label)
    }

    private func addInfoRow(_ label: String, value: String, color: UIColor = .white, to stack: UIStackView) {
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
        stack.addArrangedSubview(row)
    }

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

    /// Audition the pick immediately — through the same path navigation uses,
    /// so what you hear is exactly what you get.
    private func preview(_ sound: NavSound) {
        NavSoundPlayer.play(sound)
    }

    @objc private func qualityTapped() {
        let alert = UIAlertController(title: "Remote Streaming Quality", message: "Local network always streams at full 4K quality. This setting controls quality when streaming outside your home.", preferredStyle: .actionSheet)

        for quality in RemoteStreamQuality.allCases {
            let isCurrent = quality == RemoteStreamQuality.current
            let title = isCurrent ? "\(quality.title)  ✓" : quality.title
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                quality.save()
                self?.buildRows()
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
                self?.buildRows()
            })
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func reconnectTapped() {
        Task {
            await JellyfinAPI.shared.autoLogin()
            buildRows()
        }
    }
}
