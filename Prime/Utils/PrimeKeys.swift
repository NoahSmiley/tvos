import Foundation

/// Namespaced UserDefaults keys. All persisted state must route through here so
/// the namespace is consistent and grep-discoverable.
enum PrimeKeys {
    // Identity / auth
    static let deviceId         = "prime.deviceId"
    static let jellyfinToken    = "prime.jellyfinToken"
    static let jellyfinUserId   = "prime.jellyfinUserId"

    // User config (Settings)
    static let jellyfinServerURL = "prime.jellyfinServerURL"
    static let jellyfinUsername  = "prime.jellyfinUsername"
    static let jellyfinPassword  = "prime.jellyfinPassword"
    static let jellyfinLanHost   = "prime.jellyfinLanHost"
    static let xtreamServerURL   = "prime.xtreamServerURL"
    static let xtreamUsername    = "prime.xtreamUsername"
    static let xtreamPassword    = "prime.xtreamPassword"

    // Playback / UI state
    static let remoteQuality     = "prime.remoteQuality"
    static let posterSelections  = "prime.posterSelections"
    static let favoriteChannels  = "prime.favoriteChannels"
    static let recentChannels    = "prime.recentChannels"
    static let backgroundTheme   = "prime.backgroundTheme"
}
