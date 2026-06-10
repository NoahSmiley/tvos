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

    // The crown — one favorite movie, one favorite show
    static let favoriteMovieId   = "prime.favoriteMovieId"
    static let favoriteShowId    = "prime.favoriteShowId"
}

// MARK: - The Crown

/// The user's single favorite movie and single favorite show — long-press a
/// poster to crown it. Crowning a new title moves the crown (there can be
/// only one of each).
enum FavoritePicks {

    /// "Noah's Favorite" — personalized from the signed-in username.
    static var label: String {
        let name = PrimeConfig.shared.jellyfinUsername.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return "My Favorite" }
        return "\(name.prefix(1).uppercased() + name.dropFirst())'s Favorite"
    }

    private static func key(for item: JellyfinItem) -> String? {
        switch item.type {
        case "Movie":  return PrimeKeys.favoriteMovieId
        case "Series": return PrimeKeys.favoriteShowId
        default:       return nil
        }
    }

    static func canCrown(_ item: JellyfinItem) -> Bool {
        key(for: item) != nil
    }

    static func isFavorite(_ item: JellyfinItem) -> Bool {
        guard let key = key(for: item) else { return false }
        return UserDefaults.standard.string(forKey: key) == item.id
    }

    /// Crowns the item (replacing any current holder of that slot) or
    /// removes its crown. Returns the new state.
    @discardableResult
    static func toggle(_ item: JellyfinItem) -> Bool {
        guard let key = key(for: item) else { return false }
        let nowFavorite: Bool
        if isFavorite(item) {
            UserDefaults.standard.removeObject(forKey: key)
            nowFavorite = false
        } else {
            UserDefaults.standard.set(item.id, forKey: key)
            nowFavorite = true
        }
        NotificationCenter.default.post(name: .favoritePickChanged, object: nil)
        return nowFavorite
    }
}

extension Notification.Name {
    static let favoritePickChanged = Notification.Name("me.athion.prime.favoritePickChanged")
}
