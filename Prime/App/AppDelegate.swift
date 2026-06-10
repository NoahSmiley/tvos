import UIKit

extension UIFocusSoundIdentifier {
    /// The app's navigation tick — replaces the system click app-wide.
    static let navTick = UIFocusSoundIdentifier(rawValue: "me.athion.prime.navTick")
}

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        PrimeMigration.runIfNeeded()
        Task { await JellyfinAPI.shared.probeLanReachability() }

        if let tick = Bundle.main.url(forResource: "focus-nav", withExtension: "wav",
                                      subdirectory: "Sounds") {
            UIFocusSystem.register(tick, forSoundIdentifier: .navTick)
        }

        let window = UIWindow(frame: UIScreen.main.bounds)
        let rootVC = RootViewController()
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
