import UIKit


final class SidebarViewController: UIViewController {

    weak var delegate: SidebarDelegate?

    private let stackView = UIStackView()
    private let collapseButton = UIButton(type: .system)
    private(set) var menuButtons: [SidebarMenuButton] = []

    private var isExpanded = true
    private(set) var selectedDestination: SidebarDestination = .home

    // MARK: - Lifecycle

    private let glass = GlassView(style: .chrome, cornerRadius: 0)
    private let edgeHairline = UIView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupGlassBackground()
        setupMenu()
        setupCollapseButton()
        selectDestination(.home, animated: false)
    }

    // MARK: - Setup

    /// Frosted-glass backing so the rail floats over the content/artwork, with
    /// a gold-tinted hairline down its trailing edge.
    private func setupGlassBackground() {
        glass.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(glass, at: 0)

        edgeHairline.backgroundColor = AppTheme.hairline
        edgeHairline.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(edgeHairline)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: view.topAnchor),
            glass.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            edgeHairline.topAnchor.constraint(equalTo: view.topAnchor),
            edgeHairline.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            edgeHairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            edgeHairline.widthAnchor.constraint(equalToConstant: 1)
        ])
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
            stackView.topAnchor.constraint(equalTo: view.topAnchor, constant: 50),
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

    func setSidebarExpanded(_ expanded: Bool) {
        isExpanded = expanded
        collapseButton.alpha = expanded ? 1 : 0

        for button in menuButtons {
            button.setExpanded(expanded)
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
