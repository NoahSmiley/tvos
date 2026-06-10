import UIKit

protocol MediaRowDelegate: AnyObject {
    /// `sourceView` is the tapped card's artwork, used for the zoom
    /// transition into the detail page (nil when no visual source exists).
    func mediaRowDidSelectItem(_ item: JellyfinItem, from sourceView: UIView?)
}
