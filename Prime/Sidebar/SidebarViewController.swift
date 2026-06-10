import UIKit


final class SidebarViewController: UIViewController {

    weak var delegate: SidebarDelegate?

    private let stackView = UIStackView()
    private let collapseButton = UIButton(type: .system)
    private(set) var menuButtons: [SidebarMenuButton] = []

    private var isExpanded = true
    private(set) var selectedDestination: SidebarDestination = .home

    // MARK: - Lifecycle

    /// A soft left-edge scrim instead of an opaque slab. The aurora/content
    /// flows continuously *underneath* the rail (no hard seam like before);
    /// this gradient just darkens the far-left enough to keep labels legible,
    /// fading to fully transparent at the trailing edge — the way Apple TV and
    /// Netflix fade their nav into the content rather than carving a flat box.
    private let scrim = CAGradientLayer()

    private let wordmark = UILabel()
    /// "P." stand-in shown while the rail is collapsed, so the brand never
    /// fully disappears from the screen.
    private let monogram = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupScrim()
        setupWordmark()
        setupMenu()
        setupCollapseButton()
        selectDestination(.home, animated: false)
    }

    /// Brand mark anchoring the rail — every premium app has one. Type-based
    /// "PRIME" with wide tracking and a gold accent dot reads as a logo.
    private func setupWordmark() {
        let text = NSMutableAttributedString(string: "PRIME", attributes: [
            .font: AppTheme.font(26, weight: .bold),
            .foregroundColor: UIColor.white,
            .kern: 4.0
        ])
        text.append(NSAttributedString(string: ".", attributes: [
            .font: AppTheme.font(26, weight: .bold),
            .foregroundColor: AppTheme.accent
        ]))
        wordmark.attributedText = text
        wordmark.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(wordmark)

        let mono = NSMutableAttributedString(string: "P", attributes: [
            .font: AppTheme.font(26, weight: .bold),
            .foregroundColor: UIColor.white
        ])
        mono.append(NSAttributedString(string: ".", attributes: [
            .font: AppTheme.font(26, weight: .bold),
            .foregroundColor: AppTheme.accent
        ]))
        monogram.attributedText = mono
        monogram.alpha = 0
        monogram.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(monogram)

        NSLayoutConstraint.activate([
            wordmark.topAnchor.constraint(equalTo: view.topAnchor, constant: 48),
            wordmark.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 26),
            // Centered on the collapsed 88pt rail (44 from the screen edge),
            // vertically aligned with the wordmark it swaps with.
            monogram.centerYAnchor.constraint(equalTo: wordmark.centerYAnchor),
            monogram.centerXAnchor.constraint(equalTo: view.leadingAnchor, constant: 44)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The scrim hugs the rail: it reaches full transparency 32pt past the
        // trailing edge — *before* the content column starts at x=120 — so it
        // backs the rail icons without ever dimming hero text or row headers.
        // (The sidebar floats above all content, so anything wider reads as a
        // dark veil sitting on top of the page's text.)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrim.frame = CGRect(x: 0, y: 0,
                             width: view.bounds.width + 32,
                             height: view.bounds.height)
        CATransaction.commit()
    }

    // MARK: - Setup

    private func setupScrim() {
        scrim.colors = [
            UIColor.black.withAlphaComponent(0.88).cgColor,
            UIColor.black.withAlphaComponent(0.55).cgColor,
            UIColor.black.withAlphaComponent(0.2).cgColor,
            UIColor.black.withAlphaComponent(0.0).cgColor
        ]
        scrim.locations = [0.0, 0.5, 0.82, 1.0]
        scrim.startPoint = CGPoint(x: 0, y: 0.5)
        scrim.endPoint = CGPoint(x: 1, y: 0.5)
        view.layer.insertSublayer(scrim, at: 0)
    }

    private func setupMenu() {
        stackView.axis = .vertical
        stackView.spacing = 20
        stackView.alignment = .fill

        let mainDestinations: [SidebarDestination] = [.search, .home, .movies, .tvShows, .liveTV]
        let bottomDestinations: [SidebarDestination] = [.settings]

        for dest in mainDestinations {
            let button = SidebarMenuButton(destination: dest)
            button.addTarget(self, action: #selector(menuButtonTapped(_:)), for: .primaryActionTriggered)
            stackView.addArrangedSubview(button)
            menuButtons.append(button)
        }

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        stackView.addArrangedSubview(spacer)

        for dest in bottomDestinations {
            let button = SidebarMenuButton(destination: dest)
            button.addTarget(self, action: #selector(menuButtonTapped(_:)), for: .primaryActionTriggered)
            stackView.addArrangedSubview(button)
            menuButtons.append(button)
        }

        view.addSubview(stackView)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            // Sits below the wordmark.
            stackView.topAnchor.constraint(equalTo: view.topAnchor, constant: 128),
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stackView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            stackView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -120)
        ])
    }

    private func setupCollapseButton() {
        let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        collapseButton.setImage(UIImage(systemName: "sidebar.left", withConfiguration: config), for: .normal)
        collapseButton.tintColor = .gray
        collapseButton.addTarget(self, action: #selector(collapseButtonTapped), for: .primaryActionTriggered)

        view.addSubview(collapseButton)
        collapseButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            collapseButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -40),
            collapseButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            collapseButton.widthAnchor.constraint(equalToConstant: 56),
            collapseButton.heightAnchor.constraint(equalToConstant: 56)
        ])
    }

    // MARK: - Actions

    @objc private func menuButtonTapped(_ sender: SidebarMenuButton) {
        guard let dest = sender.destination else { return }
        selectDestination(dest, animated: true)
        delegate?.sidebarDidSelectDestination(dest)
    }

    @objc private func collapseButtonTapped() {
        delegate?.sidebarDidRequestToggle()
    }

    // MARK: - Selection

    func selectDestination(_ destination: SidebarDestination, animated: Bool) {
        selectedDestination = destination
        for button in menuButtons {
            button.setSelected(button.destination == destination, animated: animated)
        }
    }

    var selectedButton: SidebarMenuButton? {
        menuButtons.first { $0.destination == selectedDestination }
    }

    // MARK: - Expand / Collapse

    /// Geometry only — pair with `setLabelAlpha` so text visibility can be
    /// phased against the width animation instead of riding inside it.
    func setSidebarExpanded(_ expanded: Bool) {
        isExpanded = expanded
        for button in menuButtons {
            button.setExpanded(expanded)
        }
    }

    /// 1 = expanded chrome (labels + wordmark), 0 = collapsed chrome
    /// (monogram). Animatable from the outside.
    func setLabelAlpha(_ alpha: CGFloat) {
        collapseButton.alpha = alpha
        wordmark.alpha = alpha
        monogram.alpha = 1 - alpha
        for button in menuButtons {
            button.setLabelAlpha(alpha)
        }
    }

    // MARK: - Focus

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let selected = selectedButton {
            return [selected]
        }
        return menuButtons.isEmpty ? [] : [menuButtons[0]]
    }
}
