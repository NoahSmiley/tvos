import UIKit
import AudioToolbox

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
    static let recentChannels    = "prime.recentChannels"
    static let recentChannelData = "prime.recentChannelData"
    static let favoriteChannelData = "prime.favoriteChannelData"
    static let backgroundTheme   = "prime.backgroundTheme"

    // The crown — one favorite movie, one favorite show
    static let favoriteMovieId   = "prime.favoriteMovieId"
    static let favoriteShowId    = "prime.favoriteShowId"

    // Navigation sound
    static let navSound          = "prime.navSound"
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
    static let liveFavoritesChanged = Notification.Name("me.athion.prime.liveFavoritesChanged")
    static let epgRefreshed = Notification.Name("me.athion.prime.epgRefreshed")
}

// MARK: - My Channels (live TV favorites)

/// Favorite channels, stored as full snapshots (name/id/icon/archive flags)
/// so the My Channels shelf renders without a catalog fetch — the same
/// pattern as RecentChannels. Order = order favorited, newest last.
enum LiveFavorites {

    static func load() -> [XtreamStream] {
        guard let data = UserDefaults.standard.data(forKey: PrimeKeys.favoriteChannelData),
              let streams = try? JSONDecoder().decode([XtreamStream].self, from: data) else { return [] }
        return streams
    }

    static func isFavorite(_ streamId: Int) -> Bool {
        load().contains { $0.streamId == streamId }
    }

    /// Adds or removes; returns the new state.
    @discardableResult
    static func toggle(_ stream: XtreamStream) -> Bool {
        var streams = load()
        let nowFavorite: Bool
        if let idx = streams.firstIndex(where: { $0.streamId == stream.streamId }) {
            streams.remove(at: idx)
            nowFavorite = false
        } else {
            streams.append(stream)
            nowFavorite = true
        }
        if let data = try? JSONEncoder().encode(streams) {
            UserDefaults.standard.set(data, forKey: PrimeKeys.favoriteChannelData)
        }
        NotificationCenter.default.post(name: .liveFavoritesChanged, object: nil)
        return nowFavorite
    }
}


// MARK: - Navigation Sound

/// The click played on every focus move. Custom sounds are bundled WAVs
/// registered with UIFocusSystem at launch; "system" keeps the tvOS default
/// and "off" plays a registered silence.
enum NavSound: String, CaseIterable {
    case click, thock, pop, tick, tap, system, off

    var title: String {
        switch self {
        case .click:  return "Click"
        case .thock:  return "Thock"
        case .pop:    return "Pop"
        case .tick:   return "Tick"
        case .tap:    return "Tap"
        case .system: return "System Default"
        case .off:    return "Off"
        }
    }

    var subtitle: String {
        switch self {
        case .click:  return "Crisp tap with a low body"
        case .thock:  return "Deep, mechanical-keyboard feel"
        case .pop:    return "Soft, rounded bubble"
        case .tick:   return "Light and glassy"
        case .tap:    return "Tiny and bright"
        case .system: return "The standard tvOS click"
        case .off:    return "Silent navigation"
        }
    }

    /// Bundled file name (in Sounds/), nil for the system default.
    var fileName: String? {
        switch self {
        case .system: return nil
        case .off:    return "focus-off"
        default:      return "focus-\(rawValue)"
        }
    }

    var soundIdentifier: UIFocusSoundIdentifier? {
        guard fileName != nil else { return nil }
        return UIFocusSoundIdentifier(rawValue: "me.athion.prime.sound.\(rawValue)")
    }

    /// Read twice on every focus move (play + engine-silencing), so the
    /// defaults lookup is cached and only invalidated by `save()`.
    private static var cached: NavSound?

    static var current: NavSound {
        if let cached { return cached }
        let resolved = NavSound(rawValue: UserDefaults.standard.string(forKey: PrimeKeys.navSound) ?? "") ?? .click
        cached = resolved
        return resolved
    }

    func save() {
        UserDefaults.standard.set(rawValue, forKey: PrimeKeys.navSound)
        Self.cached = self
    }
}


/// Plays navigation sounds directly (AudioToolbox), bypassing the focus
/// engine's playback — which spatializes (pans/attenuates by the focused
/// item's screen position) and ducks during fast scrolling, making volume
/// wander. Self-played sounds are constant.
enum NavSoundPlayer {

    private static var cache: [NavSound: SystemSoundID] = [:]

    static func play(_ sound: NavSound) {
        guard sound != .off, sound != .system, let file = sound.fileName else { return }
        if cache[sound] == nil,
           let url = Bundle.main.url(forResource: file, withExtension: "wav",
                                     subdirectory: "Sounds") {
            var soundId: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &soundId) == noErr {
                cache[sound] = soundId
            }
        }
        if let soundId = cache[sound] {
            AudioServicesPlaySystemSound(soundId)
        }
    }
}


/// Launch-phase timing marks. Printed to stdout so `devicectl ... --console`
/// can capture them from a Release build on the physical box.
enum Perf {
    static let t0 = Date()
    static func mark(_ label: String) {
        let line = String(format: "[perf +%6.2fs] %@", Date().timeIntervalSince(t0), label)
        print(line)
        fflush(stdout)
        Log.info(.liveTV, "\(line)")
    }
}
