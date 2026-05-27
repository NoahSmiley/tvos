import Foundation

extension Notification.Name {
    /// Posted after a playback session ends. `userInfo["itemId"]` carries the
    /// Jellyfin item ID so listeners can decide whether to refresh.
    static let playbackStateChanged = Notification.Name("me.athion.prime.playbackStateChanged")
}
