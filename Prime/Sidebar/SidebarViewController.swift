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

    private let wordmark = PrimeWordmarkView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupScrim()
        setupWordmark()
        setupMenu()
        setupCollapseButton()
        selectDestination(.home, animated: false)
    }

    /// Brand mark anchoring the rail — a living wordmark that morphs between
    /// "PRIME." and "P." as the rail breathes.
    private func setupWordmark() {
        view.addSubview(wordmark)
        NSLayoutConstraint.activate([
            wordmark.topAnchor.constraint(equalTo: view.topAnchor, constant: 48),
            // P glyph centers on the x=44 icon column — the mark never shifts.
            wordmark.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 34)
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
            collapseButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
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
    /// phased against the width animation instead of riding inside it. The
    /// wordmark morphs on its own clock.
    func setSidebarExpanded(_ expanded: Bool) {
        isExpanded = expanded
        wordmark.setCollapsed(!expanded)
        for button in menuButtons {
            button.setExpanded(expanded)
        }
    }

    /// 1 = expanded chrome (menu labels), 0 = collapsed. Animatable from the
    /// outside.
    func setLabelAlpha(_ alpha: CGFloat) {
        collapseButton.alpha = alpha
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

// MARK: - Morphing wordmark

/// "PRIME." that breathes with the rail: collapsing, the inner letters tuck
/// into the P while the accent dot rides home beside it ("P."); expanding,
/// the dot leads back out and the letters cascade into place. One living
/// logo instead of two labels crossfading.
final class PrimeWordmarkView: UIView {

    private var letters: [UILabel] = []   // P R I M E
    private let dot = UILabel()
    private var collapsed = false

    /// Tracking between glyphs (visual stand-in for the old kern).
    private let spacing: CGFloat = 4
    /// The P is anchored on the icon column in both states — it never moves.
    private let railShift: CGFloat = 0

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        var previous: UILabel?
        for ch in ["P", "R", "I", "M", "E"] {
            let label = UILabel()
            label.text = ch
            label.font = AppTheme.font(26, weight: .bold)
            label.textColor = .white
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(
                    equalTo: previous?.trailingAnchor ?? leadingAnchor,
                    constant: previous == nil ? 0 : spacing),
                label.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            letters.append(label)
            previous = label
        }

        dot.text = "."
        dot.font = AppTheme.font(26, weight: .bold)
        dot.textColor = AppTheme.accent
        dot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dot)

        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: letters[letters.count - 1].trailingAnchor, constant: spacing),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalTo: letters[0].heightAnchor),
            trailingAnchor.constraint(equalTo: dot.trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setCollapsed(_ newValue: Bool) {
        guard newValue != collapsed else { return }
        collapsed = newValue
        layoutIfNeeded()

        let p = letters[0]
        let inner = Array(letters.dropFirst())

        if newValue {
            // Inner letters tuck toward the P, outermost first.
            for (i, letter) in inner.enumerated() {
                let tuck = -(letter.frame.minX - p.frame.maxX) * 0.7
                UIView.animate(withDuration: 0.26,
                               delay: Double(inner.count - 1 - i) * 0.035,
                               options: [.curveEaseIn, .allowUserInteraction, .beginFromCurrentState]) {
                    letter.alpha = 0
                    letter.transform = CGAffineTransform(translationX: tuck, y: 0)
                }
            }
            // The dot rides home beside the P on a spring; the P eases onto
            // the icon column.
            let dotHome = (p.frame.maxX + spacing + railShift) - dot.frame.minX
            UIView.animate(withDuration: 0.55, delay: 0.08,
                           usingSpringWithDamping: 0.78, initialSpringVelocity: 0.4,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.dot.transform = CGAffineTransform(translationX: dotHome, y: 0)
                p.transform = CGAffineTransform(translationX: self.railShift, y: 0)
            }
        } else {
            // Dot leads back out; letters cascade into place behind it.
            UIView.animate(withDuration: 0.5, delay: 0,
                           usingSpringWithDamping: 0.8, initialSpringVelocity: 0.3,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.dot.transform = .identity
                p.transform = .identity
            }
            for (i, letter) in inner.enumerated() {
                UIView.animate(withDuration: 0.32, delay: 0.06 + Double(i) * 0.04,
                               options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) {
                    letter.alpha = 1
                    letter.transform = .identity
                }
            }
        }
    }
}
