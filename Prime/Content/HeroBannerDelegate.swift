import Foundation

protocol HeroBannerDelegate: AnyObject {
    /// "Play" — resolve and start playback immediately.
    func heroBannerDidRequestPlay(_ item: JellyfinItem)
    /// "Details" — open the item's detail page.
    func heroBannerDidSelectItem(_ item: JellyfinItem)
}
