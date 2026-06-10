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

        let window = UIWindow(frame: UIScreen.main.bounds)
        let rootVC = RootViewController()
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
