import UIKit

extension UIView {
    /// True if this view or any descendant currently holds focus. Used to
    /// decide whether a view-hierarchy rebuild needs to re-resolve focus so it
    /// doesn't get stranded (a common tvOS bug when reloadData/removeFromSuperview
    /// destroys the focused cell).
    var containsFocusedView: Bool {
        if isFocused { return true }
        for sub in subviews where sub.containsFocusedView { return true }
        return false
    }
}
