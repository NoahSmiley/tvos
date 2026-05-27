import UIKit

extension UIViewController {
    /// Subscribes the view controller to `.backgroundThemeChanged`. The handler
    /// is invoked on the main queue every time the background theme changes
    /// (and removed automatically when the view controller deallocs).
    func observeBackgroundTheme(_ handler: @escaping (UIColor) -> Void) {
        NotificationCenter.default.addObserver(
            forName: .backgroundThemeChanged,
            object: nil,
            queue: .main
        ) { _ in handler(AppTheme.background) }
    }
}
