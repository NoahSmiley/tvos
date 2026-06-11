import UIKit


@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        PrimeMigration.runIfNeeded()
        Task { await JellyfinAPI.shared.probeLanReachability() }

        // Register the navigation sound library; the user's pick is applied
        // per focus move in RootViewController.
        for sound in NavSound.allCases {
            guard let file = sound.fileName, let id = sound.soundIdentifier,
                  let url = Bundle.main.url(forResource: file, withExtension: "wav",
                                            subdirectory: "Sounds") else { continue }
            UIFocusSystem.register(url, forSoundIdentifier: id)
        }

        let window = PrimeWindow(frame: UIScreen.main.bounds)
        let rootVC = RootViewController()
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        self.window = window
        return true
    }

    /// The network most plausibly changed while the app was suspended (took
    /// the Apple TV to another house, server moved, VPN toggled). Re-verify
    /// the LAN route now so the next playback doesn't target a dead host.
    func applicationDidBecomeActive(_ application: UIApplication) {
        Task { await JellyfinAPI.shared.probeLanReachability(force: true) }
    }
}


/// The one layer AVPlayerViewController cannot pre-empt. Play/pause presses
/// are consumed by the player controller's internal transport before they
/// reach pressesBegan or gesture recognizers — for the live player (whose
/// strictly-live stream the system refuses to pause) we intercept at the
/// window and drive the pause ourselves.
final class PrimeWindow: UIWindow {
    override func sendEvent(_ event: UIEvent) {
        if let pressesEvent = event as? UIPressesEvent,
           pressesEvent.allPresses.contains(where: { $0.type == .playPause && $0.phase == .began }),
           let live = Self.topLivePlayer(from: rootViewController) {
            live.playPausePressed()
            return
        }
        super.sendEvent(event)
    }

    private static func topLivePlayer(from root: UIViewController?) -> LiveTVPlayerViewController? {
        var top = root
        while let presented = top?.presentedViewController { top = presented }
        return top as? LiveTVPlayerViewController
    }
}
