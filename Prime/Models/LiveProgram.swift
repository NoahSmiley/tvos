import Foundation

/// A guide entry with real dates — the app-facing program type. Replaces
/// passing provider date STRINGS around (every consumer used to re-parse
/// them through a DateFormatter).
struct LiveProgram: Hashable, Codable {
    let title: String
    let desc: String?
    let start: Date
    let end: Date

    var isOnNow: Bool {
        let now = Date()
        return now >= start && now < end
    }

    var isPast: Bool { end <= Date() }

    /// 0…1 elapsed fraction while airing.
    var progress: Double {
        guard end > start else { return 0 }
        return min(max(Date().timeIntervalSince(start) / end.timeIntervalSince(start), 0), 1)
    }

    var minutesRemaining: Int? {
        let remaining = end.timeIntervalSince(Date())
        guard remaining > 0 else { return nil }
        return Int(remaining / 60)
    }

    var durationMinutes: Int {
        max(1, Int(end.timeIntervalSince(start) / 60))
    }
}
