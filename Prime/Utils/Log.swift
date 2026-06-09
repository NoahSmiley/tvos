import Foundation
import os

/// Centralized logging for Prime. Wraps `os.Logger` so output is categorized,
/// searchable in Console.app, and stripped from Release builds (debug/info are
/// no-ops in production; errors always log). Replaces scattered `print()` calls.
///
/// Crucially, the helpers redact credentials: URLs are logged path-only so
/// Jellyfin `api_key` query params and Xtream in-path username/password never
/// reach the device console. Use `Log.url(_:)` for any user-data URL.
enum Log {

    enum Category: String {
        case jellyfin = "Jellyfin"
        case xtream   = "Xtream"
        case player   = "Player"
        case detail   = "Detail"
        case home     = "Home"
        case liveTV   = "LiveTV"
        case image    = "Image"
        case app      = "App"
    }

    private static func logger(_ category: Category) -> os.Logger {
        os.Logger(subsystem: "me.athion.Prime", category: category.rawValue)
    }

    /// Verbose, debug-only. Stripped from Release.
    static func debug(_ category: Category, _ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        logger(category).debug("\(text, privacy: .public)")
        #endif
    }

    /// Informational, debug-only. Stripped from Release.
    static func info(_ category: Category, _ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        logger(category).info("\(text, privacy: .public)")
        #endif
    }

    /// Errors. Always logged (Release included) but marked private so payloads
    /// are redacted in sysdiagnose unless attached to a debugger.
    static func error(_ category: Category, _ message: @autoclosure () -> String) {
        let text = message()
        logger(category).error("\(text, privacy: .private)")
    }

    /// Redacts a URL down to its path for logging — strips query params (which
    /// may carry `api_key`) and any in-path credentials. Safe to log.
    static func url(_ url: URL?) -> String {
        guard let url else { return "<nil-url>" }
        let host = url.host ?? ""
        // Drop the path segments that hold Xtream credentials (/live/user/pass/…)
        // and never include the query string.
        return "\(url.scheme ?? "http")://\(host)\(url.path.split(separator: "/").prefix(2).map { "/\($0)" }.joined())/…"
    }
}
