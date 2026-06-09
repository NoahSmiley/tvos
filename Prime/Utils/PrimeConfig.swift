import Foundation

/// Runtime configuration for Prime. Reads from UserDefaults (set via the Settings
/// screen) and falls back to values bundled in `Secrets.plist` when present.
/// `Secrets.plist` is gitignored; `Secrets.example.plist` shows the schema.
final class PrimeConfig {

    static let shared = PrimeConfig()

    private let defaults = UserDefaults.standard
    private let bundled: [String: Any]

    private init() {
        if let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
           let data = try? Data(contentsOf: url),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            bundled = plist
        } else {
            bundled = [:]
        }
    }

    // MARK: - Jellyfin

    var jellyfinServerURL: URL? {
        URL(string: string(for: PrimeKeys.jellyfinServerURL, bundledKey: "JellyfinServerURL") ?? "")
    }

    var jellyfinUsername: String {
        string(for: PrimeKeys.jellyfinUsername, bundledKey: "JellyfinUsername") ?? ""
    }

    var jellyfinPassword: String {
        // Prefer Keychain (where setJellyfin writes it); fall back to legacy
        // UserDefaults and then bundled Secrets.plist.
        if let kc = Keychain.string(for: PrimeKeys.jellyfinPassword), !kc.isEmpty { return kc }
        return string(for: PrimeKeys.jellyfinPassword, bundledKey: "JellyfinPassword") ?? ""
    }

    /// Optional LAN URL used when reachable for high-bitrate playback.
    var jellyfinLanURL: URL? {
        guard let raw = string(for: PrimeKeys.jellyfinLanHost, bundledKey: "JellyfinLanHost"),
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    func setJellyfin(serverURL: String, username: String, password: String) {
        defaults.set(serverURL, forKey: PrimeKeys.jellyfinServerURL)
        defaults.set(username,  forKey: PrimeKeys.jellyfinUsername)
        // Password is a credential → Keychain, never UserDefaults.
        Keychain.set(password, for: PrimeKeys.jellyfinPassword)
    }

    // MARK: - Xtream IPTV

    var xtreamServerURL: String {
        string(for: PrimeKeys.xtreamServerURL, bundledKey: "XtreamServerURL") ?? ""
    }

    var xtreamUsername: String {
        string(for: PrimeKeys.xtreamUsername, bundledKey: "XtreamUsername") ?? ""
    }

    var xtreamPassword: String {
        string(for: PrimeKeys.xtreamPassword, bundledKey: "XtreamPassword") ?? ""
    }

    var isXtreamConfigured: Bool {
        !xtreamServerURL.isEmpty && !xtreamUsername.isEmpty && !xtreamPassword.isEmpty
    }

    // MARK: - Helpers

    private func string(for udKey: String, bundledKey: String) -> String? {
        if let v = defaults.string(forKey: udKey), !v.isEmpty { return v }
        return bundled[bundledKey] as? String
    }
}
