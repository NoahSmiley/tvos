import UIKit

final class RootViewController: UIViewController {

    let sidebarVC = SidebarViewController()
    private let contentContainerView = UIView()
    /// Dims the full-bleed content while the nav rail is expanded — content
    /// never reflows (the cheap tell); it recedes behind the rail instead.
    private let contentDimView = UIView()

    private var sidebarWidthConstraint: NSLayoutConstraint!
    private let expandedWidth: CGFloat = 400
    private let collapsedWidth: CGFloat = 88

    private(set) var isSidebarExpanded = false
    private var focusIsInSidebar = true
    private var suppressSidebarExpand = false

    /// False until content first becomes focusable. During boot, focus has
    /// to rest on the rail (nothing else exists yet) — but the rail must NOT
    /// expand over the loading page; the app opens on the home screen, not
    /// in the nav drawer.
    private var hasBootstrappedFocus = false
    private var didApplyInitialSidebarState = false

    private var currentContentVC: UIViewController?
    private var currentDestination: SidebarDestination?
    private var cachedVCs: [SidebarDestination: UIViewController] = [:]
    private var navigationStack: [(vc: UIViewController, destination: SidebarDestination?, focusedView: UIView?)] = []

    // Remember which content view had focus before entering sidebar
    private weak var lastFocusedContentView: UIView?

    // The most recently focused view anywhere (tracked in didUpdateFocus) —
    // replaces the deprecated UIScreen.main.focusedView for nav-stack restore.
    private weak var lastTrackedFocusedView: UIView?

    // Focus guide that covers the sidebar area — intercepts left-swipes from content
    // and directs them to the selected button
    private let sidebarFocusGuide = UIFocusGuide()

    // Focus guide in the gap for right-swipes from sidebar to content
    private let contentFocusGuide = UIFocusGuide()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.background
        observeBackgroundTheme { [weak self] color in self?.view.backgroundColor = color }
        setupBackdrop()
        // Artwork-color bleed sits on top of the dark canvas (so a focused
        // poster tints the corner) but still behind all chrome/content.
        AmbientBackground.shared.install(in: backdrop)
        setupContentContainer()
        setupContentDim()
        setupSidebar()
        setupFocusGuides()
        sidebarVC.delegate = self
        #if DEBUG
        // Audit hook: boot straight into a tab in the simulator
        // (SIMCTL_CHILD_PRIME_BOOT_TAB=liveTV) — the sim's hardware-keyboard
        // routing is unreliable, so visual audits need a direct door.
        if let boot = ProcessInfo.processInfo.environment["PRIME_BOOT_TAB"],
           let dest = SidebarDestination.allCases.first(where: { "\($0)" == boot }) {
            navigateTo(dest)
            sidebarVC.selectDestination(dest, animated: false)
            // Booting into a non-home tab skips the home hero's focus
            // handshake — complete it so focus enters the content (otherwise
            // the rail holds focus and overrides every programmatic update).
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.contentDidBecomeFocusable()
            }
        } else {
            navigateTo(.home)
        }
        #else
        navigateTo(.home)
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        AmbientBackground.shared.layout()
        // Apply the collapsed boot state once frames exist (the wordmark
        // morph computes from live geometry).
        if !didApplyInitialSidebarState {
            didApplyInitialSidebarState = true
            sidebarVC.setSidebarExpanded(false)
            sidebarVC.setLabelAlpha(0)
        }
    }

    /// Called when the content area first has something focusable (the hero
    /// populated, or an error card appeared): move focus off the rail and
    /// into the page, ending the boot state.
    func contentDidBecomeFocusable() {
        guard !hasBootstrappedFocus else { return }
        hasBootstrappedFocus = true
        focusIsInSidebar = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private let backdrop = CinematicBackdrop()

    /// Cinematic near-black canvas at the very back, behind the artwork glow
    /// and all content.
    private func setupBackdrop() {
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)
    }

    // MARK: - Layout

    /// Content is full-bleed — it owns the entire screen, edge to edge, and
    /// the nav rail floats *over* it. Premium TV apps never box their artwork
    /// into a column beside the nav.
    private func setupContentContainer() {
        view.addSubview(contentContainerView)
        contentContainerView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            contentContainerView.topAnchor.constraint(equalTo: view.topAnchor),
            contentContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupContentDim() {
        contentDimView.backgroundColor = .black
        // Boots clear — the app opens on the home page, rail collapsed.
        contentDimView.alpha = 0
        contentDimView.isUserInteractionEnabled = false
        contentDimView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentDimView)

        NSLayoutConstraint.activate([
            contentDimView.topAnchor.constraint(equalTo: view.topAnchor),
            contentDimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentDimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentDimView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupSidebar() {
        addChild(sidebarVC)
        view.addSubview(sidebarVC.view)
        sidebarVC.view.translatesAutoresizingMaskIntoConstraints = false
        sidebarVC.didMove(toParent: self)

        sidebarWidthConstraint = sidebarVC.view.widthAnchor.constraint(equalToConstant: collapsedWidth)

        NSLayoutConstraint.activate([
            sidebarVC.view.topAnchor.constraint(equalTo: view.topAnchor),
            sidebarVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sidebarVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebarWidthConstraint
        ])
    }

    private func setupFocusGuides() {
        // This guide sits between sidebar and content, full height.
        // When focus is in sidebar → points right to content (or last focused content view).
        // When focus is in content → points left to the selected sidebar button.
        view.addLayoutGuide(contentFocusGuide)
        NSLayoutConstraint.activate([
            contentFocusGuide.topAnchor.constraint(equalTo: view.topAnchor),
            contentFocusGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentFocusGuide.leadingAnchor.constraint(equalTo: sidebarVC.view.trailingAnchor),
            contentFocusGuide.widthAnchor.constraint(equalToConstant: 20)
        ])
        contentFocusGuide.preferredFocusEnvironments = [contentContainerView]

        // This guide overlaps the collapsed sidebar area. When the sidebar is collapsed
        // and focus comes from the right (content), this catches it before the focus engine
        // can pick a button by Y-position, and routes to the selected button.
        view.addLayoutGuide(sidebarFocusGuide)
        NSLayoutConstraint.activate([
            sidebarFocusGuide.topAnchor.constraint(equalTo: view.topAnchor),
            sidebarFocusGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebarFocusGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sidebarFocusGuide.widthAnchor.constraint(equalTo: sidebarVC.view.widthAnchor)
        ])
        sidebarFocusGuide.isEnabled = false
    }

    // MARK: - Sidebar Expand/Collapse

    private func animateSidebar(expanded: Bool) {
        guard expanded != isSidebarExpanded else { return }
        isSidebarExpanded = expanded
        let targetWidth = expanded ? expandedWidth : collapsedWidth

        // Two-phase choreography keeps text from sliding/re-truncating while
        // the rail resizes: collapsing hides labels FIRST, expanding reveals
        // them AFTER the width has mostly settled.
        sidebarWidthConstraint.constant = targetWidth
        sidebarVC.setSidebarExpanded(expanded)

        if expanded {
            UIView.animate(withDuration: Motion.standard, delay: 0,
                           usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3,
                           options: [.curveEaseOut, .allowUserInteraction]) {
                self.contentDimView.alpha = 0.45
                self.view.layoutIfNeeded()
            }
            UIView.animate(withDuration: 0.22, delay: 0.14,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.sidebarVC.setLabelAlpha(1)
            }
        } else {
            UIView.animate(withDuration: 0.1, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.sidebarVC.setLabelAlpha(0)
            }
            UIView.animate(withDuration: Motion.standard, delay: 0.05,
                           usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3,
                           options: [.curveEaseOut, .allowUserInteraction]) {
                self.contentDimView.alpha = 0
                self.view.layoutIfNeeded()
            }
        }
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)

        guard let next = context.nextFocusedView else { return }
        lastTrackedFocusedView = next

        // Custom navigation sounds play here, at constant volume.
        if context.previouslyFocusedItem != nil {
            NavSoundPlayer.play(NavSound.current)
        }
        let nextInSidebar = next.isDescendant(of: sidebarVC.view)
        let prevInContent = context.previouslyFocusedView.map { $0.isDescendant(of: contentContainerView) } ?? false
        let prevInSidebar = context.previouslyFocusedView.map { $0.isDescendant(of: sidebarVC.view) } ?? false

        // Save the last focused content view when leaving content
        if nextInSidebar && prevInContent, let prev = context.previouslyFocusedView {
            lastFocusedContentView = prev
        }

        // Hide/show search UI based on sidebar state
        if let searchVC = currentContentVC as? SearchViewController {
            if nextInSidebar {
                searchVC.dismissSearch()
            } else {
                searchVC.showSearch()
            }
        }

        focusIsInSidebar = nextInSidebar
        if !nextInSidebar { hasBootstrappedFocus = true }

        // Update focus guides based on where focus is now
        if nextInSidebar {
            // Focus is in sidebar — disable the sidebar overlay guide so user can navigate tabs
            sidebarFocusGuide.isEnabled = false
            // Ambient bleed is a content affordance; fade it out in the sidebar.
            AmbientBackground.shared.clear()

            // Content guide points back to last focused content view. Fall
            // back to the content VC itself (not its container view) so the
            // VC's preferredFocusEnvironments decides the landing spot —
            // a bare geometric search can fail on pages whose nearest
            // focusables sit under the expanded rail.
            if let saved = lastFocusedContentView, saved.window != nil, saved.canBecomeFocused {
                contentFocusGuide.preferredFocusEnvironments = [saved]
            } else if let content = currentContentVC {
                contentFocusGuide.preferredFocusEnvironments = [content]
            } else {
                contentFocusGuide.preferredFocusEnvironments = [contentContainerView]
            }
        } else {
            // Focus is in content — enable the sidebar overlay guide pointing to selected button
            // This intercepts left-swipes before the focus engine can pick by Y-position
            if let btn = sidebarVC.selectedButton {
                sidebarFocusGuide.preferredFocusEnvironments = [btn]
                contentFocusGuide.preferredFocusEnvironments = [btn]
            }
            sidebarFocusGuide.isEnabled = true
        }

        // Expand/collapse
        if suppressSidebarExpand {
            if !nextInSidebar {
                // During back navigation, don't expand the rail even if focus
                // passes through it on the way to content.
                suppressSidebarExpand = false
                if isSidebarExpanded {
                    coordinator.addCoordinatedAnimations({
                        self.animateSidebar(expanded: false)
                    }, completion: nil)
                }
            } else if prevInSidebar {
                // Focus is MOVING within the rail — that's the user
                // deliberately navigating it, not a transient pass-through.
                // Stop suppressing and open up.
                suppressSidebarExpand = false
                if !isSidebarExpanded {
                    coordinator.addCoordinatedAnimations({
                        self.animateSidebar(expanded: true)
                    }, completion: nil)
                }
            }
        } else if nextInSidebar && !isSidebarExpanded && hasBootstrappedFocus {
            coordinator.addCoordinatedAnimations({
                self.animateSidebar(expanded: true)
            }, completion: nil)
        } else if !nextInSidebar && isSidebarExpanded {
            coordinator.addCoordinatedAnimations({
                self.animateSidebar(expanded: false)
            }, completion: nil)
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if focusIsInSidebar {
            return [sidebarVC]
        } else if let saved = lastFocusedContentView, saved.window != nil {
            return [saved]
        } else if let content = currentContentVC {
            return [content]
        }
        return [sidebarVC]
    }

    // MARK: - Navigation

    func navigateTo(_ destination: SidebarDestination) {
        // Don't reload if we're already on this tab
        guard destination != currentDestination else { return }
        Log.info(.app, "navigateTo \(destination)")
        currentDestination = destination

        // Use cached VC if available, otherwise create new
        let newVC: UIViewController
        if let cached = cachedVCs[destination] {
            newVC = cached
        } else {
            switch destination {
            case .home:
                newVC = HomeViewController()
            case .movies:
                newVC = LibraryViewController(libraryType: .movies)
            case .tvShows:
                newVC = LibraryViewController(libraryType: .tvShows)
            case .liveTV:
                newVC = LiveTVViewController()
            case .search:
                newVC = SearchViewController()
            case .settings:
                newVC = SettingsViewController()
            }
            cachedVCs[destination] = newVC
        }

        lastFocusedContentView = nil
        transitionToContent(newVC)
    }

    /// Push a detail view into the content area (keeps sidebar visible).
    func showDetail(_ detailVC: UIViewController) {
        // Save current state to stack before navigating, including the currently
        // focused view. We track focus ourselves in didUpdateFocus
        // (`lastTrackedFocusedView`) instead of the deprecated
        // UIScreen.main.focusedView.
        if let currentVC = currentContentVC {
            navigationStack.append((vc: currentVC, destination: currentDestination, focusedView: lastTrackedFocusedView))
        }
        currentDestination = nil
        lastFocusedContentView = nil
        transitionToContent(detailVC)
        // Hand focus to the incoming page now (it's focusable at alpha 0.02)
        // instead of letting it linger on the covered card and pop later.
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// Go back to the previous page in the navigation stack
    func goBack() {
        guard let previous = navigationStack.popLast() else { return }
        suppressSidebarExpand = true
        focusIsInSidebar = false
        currentDestination = previous.destination
        lastFocusedContentView = previous.focusedView
        transitionToContent(previous.vc)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func transitionToContent(_ newVC: UIViewController) {
        let oldVC = currentContentVC

        if newVC.parent !== self {
            addChild(newVC)
        }
        let isReturning = (newVC.view.superview === contentContainerView)

        // ONE rule: the incoming page fades in OVER the outgoing page, which
        // stays fully opaque beneath it and merely recedes in scale. The
        // screen is always fully covered — no mid-transition dip to black,
        // which is what read as jank. Motion is carried by at most two
        // things: the cover-fade and (for card taps) the lifting artwork.
        if !isReturning {
            contentContainerView.addSubview(newVC.view)
            newVC.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                newVC.view.topAnchor.constraint(equalTo: contentContainerView.topAnchor),
                newVC.view.leadingAnchor.constraint(equalTo: contentContainerView.leadingAnchor),
                newVC.view.trailingAnchor.constraint(equalTo: contentContainerView.trailingAnchor),
                newVC.view.bottomAnchor.constraint(equalTo: contentContainerView.bottomAnchor)
            ])
            // Pay the page's first layout pass NOW, before the animation
            // clock starts — otherwise it eats the entrance's first frames.
            contentContainerView.layoutIfNeeded()
        } else {
            // Kept-alive page: scroll offset, layout, and cell state are
            // exactly as the user left them. Unhiding bypasses UIKit's
            // appearance machinery, so fire it manually — pages rely on
            // viewWillAppear to catch up on state they missed while hidden.
            newVC.beginAppearanceTransition(true, animated: false)
            newVC.view.isHidden = false
            newVC.endAppearanceTransition()
            contentContainerView.bringSubviewToFront(newVC.view)
        }

        // The whole transition: the incoming page dissolves in over the
        // outgoing page, which stays fully opaque and perfectly still.
        // No snapshots, no scaling — artwork never inflates or collapses.
        // Arrival personality comes from the page's own entrance cascade
        // and the focus feedback, the way the reference apps do it.
        //
        // (Alpha starts at 0.02, not 0: the focus engine skips alpha-0
        // views, and focus must be restorable into the page from frame one
        // or it bounces via the hero and visibly re-scrolls.)
        newVC.view.alpha = 0.02
        newVC.view.transform = .identity

        // Browse pages have clear backgrounds (they live over the shared
        // canvas), so the outgoing page would bleed through them even at
        // full alpha — the departing movie backdrop visibly lingering
        // "behind" the home page. Back the incoming page opaquely for the
        // dissolve; restoring clear at completion is invisible because the
        // canvas is the same color.
        let hadClearBackground = (newVC.view.backgroundColor == nil
            || newVC.view.backgroundColor == .clear)
        if hadClearBackground {
            newVC.view.backgroundColor = AppTheme.background
        }

        UIView.animate(withDuration: 0.32, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction]) {
            newVC.view.alpha = 1
        } completion: { [weak self] _ in
            if hadClearBackground {
                newVC.view.backgroundColor = .clear
            }
            guard let self else { return }

            // If the handoff wanted focus in the page but nothing there was
            // focusable yet (fresh tab, data still loading), focus is
            // stranded on the rail. Re-run the update now that the page has
            // had the whole dissolve to populate. Gated on stranded focus
            // only — never yanks focus the user has already moved.
            if !self.focusIsInSidebar,
               let focused = UIFocusSystem(for: self)?.focusedItem as? UIView,
               focused.isDescendant(of: self.sidebarVC.view) {
                self.setNeedsFocusUpdate()
                self.updateFocusIfNeeded()
            }

            // Settle the departed page the moment it is fully covered —
            // never earlier (visible pop) and never later (lingering bleed).
            guard let oldVC, oldVC !== newVC else { return }
            // Rapid re-navigation can make it current again — never tear
            // down the active page.
            guard oldVC !== self.currentContentVC else {
                oldVC.view.alpha = 1
                return
            }
            // Pages the user can come back to (nav stack, cached tabs) are
            // HIDDEN in place, never detached: detaching collapses their
            // scroll views' contentSize on re-attach, clamping the offset to
            // the top — the old "re-scrolls from the top" bug.
            let keepAlive = self.navigationStack.contains { $0.vc === oldVC }
                || self.cachedVCs.values.contains { $0 === oldVC }
            oldVC.view.alpha = 1
            if keepAlive {
                oldVC.beginAppearanceTransition(false, animated: false)
                oldVC.view.isHidden = true
                oldVC.endAppearanceTransition()
            } else {
                oldVC.view.removeFromSuperview()
                oldVC.willMove(toParent: nil)
                oldVC.removeFromParent()
            }
        }

        newVC.didMove(toParent: self)
        currentContentVC = newVC
    }

    // MARK: - Focus Sound

    /// "System" defers to the tvOS click. Custom sounds resolve to registered
    /// SILENCE here and are self-played in didUpdateFocus instead — the focus
    /// engine spatializes its sounds (pan/volume by screen position) and
    /// ducks them while scrolling fast, which made the click volume wander.
    override func soundIdentifierForFocusUpdate(in context: UIFocusUpdateContext) -> UIFocusSoundIdentifier? {
        switch NavSound.current {
        case .system: return .default
        default:      return NavSound.off.soundIdentifier
        }
    }

    // MARK: - Back Button

    /// Back walks the hierarchy: open rail closes first; detail pages pop;
    /// non-home tabs funnel to Home; and from Home itself — the app's root —
    /// Back hands off to the system and leaves to the Apple TV home screen.
    private var menuShouldExitApp: Bool {
        navigationStack.isEmpty && !focusIsInSidebar && currentDestination == .home
    }

    /// Menu/Back must be handled in BOTH press phases. The system's
    /// suspend-to-home behavior needs the full began→ended sequence, and
    /// conversely swallowing only `pressesBegan` looks fine in the simulator
    /// (Esc key mapping) but on hardware the app exits when the release
    /// reaches super.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) {
            // Forward to the system only when Back means "leave the app".
            if menuShouldExitApp {
                super.pressesBegan(presses, with: event)
            }
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            if focusIsInSidebar {
                // Rail is open: Back closes it and returns to the page.
                // Suppress re-expansion in case the handoff bounces through
                // a rail button before settling in content.
                suppressSidebarExpand = true
                animateSidebar(expanded: false)
                focusIsInSidebar = false
                setNeedsFocusUpdate()
                updateFocusIfNeeded()
            } else if !navigationStack.isEmpty {
                goBack()
            } else if currentDestination != .home {
                // Tab roots funnel back to Home, the app's root level.
                navigateTo(.home)
                sidebarVC.selectDestination(.home, animated: true)
                setNeedsFocusUpdate()
                updateFocusIfNeeded()
            } else {
                // Home root: leave the app.
                super.pressesEnded(presses, with: event)
            }
            return
        }
        super.pressesEnded(presses, with: event)
    }
}

// MARK: - SidebarDelegate

extension RootViewController: SidebarDelegate {
    /// Selecting a rail item commits to it: the rail collapses and focus
    /// hands off to the content page. Keeping the rail expanded made content
    /// entry depend on focusing items *under* the 400pt rail, which the focus
    /// engine treats as occluded — movements silently died.
    func sidebarDidSelectDestination(_ destination: SidebarDestination) {
        navigateTo(destination)
        // A first-visit tab may have nothing focusable yet (its data is still
        // loading), so the focus handoff below can strand focus inside the
        // rail — and any sidebar-internal focus change would then hit the
        // expand branch in didUpdateFocus and visibly bounce the rail back
        // open. Suppress expansion until focus actually reaches content.
        suppressSidebarExpand = true
        animateSidebar(expanded: false)
        focusIsInSidebar = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    func sidebarDidRequestToggle() {
        animateSidebar(expanded: !isSidebarExpanded)
    }
}
