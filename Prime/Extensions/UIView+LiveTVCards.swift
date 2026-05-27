import UIKit

extension UIView {
    /// Recursively pushes an EPG snapshot into every `LiveTVCard` in this subtree.
    /// Returns the number of cards updated.
    @discardableResult
    func updateLiveTVCards(epg: [Int: XtreamEPGEntry]) -> Int {
        var count = 0
        if let card = self as? LiveTVCard {
            card.updateEPG(from: epg)
            count += 1
        }
        for sub in subviews {
            count += sub.updateLiveTVCards(epg: epg)
        }
        return count
    }
}
