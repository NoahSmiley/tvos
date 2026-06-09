import UIKit
import ObjectiveC

private var themeObserverKey: UInt8 = 0

extension UIViewController {
    /// Subscribes the view controller to `.backgroundThemeChanged`. The handler
    /// is invoked on the main queue every time the background theme changes.
    ///
    /// The returned observer token is retained on the view controller via an
    /// associated object and removed automatically in the VC's dealloc, so
    /// callers no longer need their own `deinit`. (The previous version dropped
    /// the token, leaking an observer per VC for the process lifetime.)
    func observeBackgroundTheme(_ handler: @escaping (UIColor) -> Void) {
        let token = NotificationCenter.default.addObserver(
            forName: .backgroundThemeChanged,
            object: nil,
            queue: .main
        ) { _ in handler(AppTheme.background) }

        // Wrap in a small box that removes the observer when it deallocs —
        // which happens when the owning VC deallocs, since the box is held as
        // an associated object on the VC.
        let box = ThemeObserverBox(token: token)
        objc_setAssociatedObject(self, &themeObserverKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

/// Holds a NotificationCenter token and removes it on dealloc.
private final class ThemeObserverBox {
    private let token: NSObjectProtocol
    init(token: NSObjectProtocol) { self.token = token }
    deinit { NotificationCenter.default.removeObserver(token) }
}
