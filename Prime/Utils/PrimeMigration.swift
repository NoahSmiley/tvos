import Foundation

/// One-shot migration of legacy `flicker*` UserDefaults keys to the `prime.*`
/// namespace. Runs on every launch but does nothing once the marker is set.
enum PrimeMigration {

    private static let markerKey = "prime.migration.flickerToPrime.v1"

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: markerKey) else { return }

        let mapping: [(legacy: String, modern: String)] = [
            ("flickerDeviceId",         PrimeKeys.deviceId),
            ("flickerAccessToken",      PrimeKeys.jellyfinToken),
            ("flickerUserId",           PrimeKeys.jellyfinUserId),
            ("flickerPosterSelections", PrimeKeys.posterSelections),
            ("flickerFavoriteChannels", PrimeKeys.favoriteChannels),
            ("flickerRecentChannels",   PrimeKeys.recentChannels),
            ("flickerRemoteQuality",    PrimeKeys.remoteQuality),
        ]

        for (legacy, modern) in mapping {
            guard let value = defaults.object(forKey: legacy) else { continue }
            if defaults.object(forKey: modern) == nil {
                defaults.set(value, forKey: modern)
            }
            defaults.removeObject(forKey: legacy)
        }

        defaults.set(true, forKey: markerKey)
    }
}
