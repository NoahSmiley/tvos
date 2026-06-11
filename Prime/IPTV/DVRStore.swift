import Foundation

/// Virtual DVR: "recording" a program saves a pointer, and playback streams
/// from the provider's catch-up archive — zero local storage, available the
/// moment the show ends (or from its start while still airing). Expiry
/// follows the channel's archive window.
struct DVRRecording: Codable, Equatable {
    let id: UUID
    let streamId: Int
    let channelName: String
    let streamIcon: String?
    /// Days of archive the channel advertises; drives expiry.
    let archiveDays: Int
    let title: String
    let desc: String?
    let start: Date
    let end: Date

    enum State {
        case scheduled      // hasn't started airing
        case recording      // airing now — playable from the start already
        case available      // aired, inside the archive window
        case expired        // fell out of the provider's archive
    }

    var state: State {
        let now = Date()
        if start > now { return .scheduled }
        if end > now { return .recording }
        if start < now.addingTimeInterval(-Double(max(archiveDays, 1)) * 86_400) { return .expired }
        return .available
    }

    var stateLabel: String {
        switch state {
        case .scheduled: return "SCHEDULED"
        case .recording: return "RECORDING"
        case .available: return "READY"
        case .expired: return "EXPIRED"
        }
    }
}

enum DVRStore {

    private static let defaultsKey = "dvr.recordings"

    static func all() -> [DVRRecording] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let list = try? JSONDecoder().decode([DVRRecording].self, from: data) else { return [] }
        return list.sorted { $0.start > $1.start }
    }

    static func add(stream: XtreamStream, program: LiveProgram) {
        var list = all()
        guard !list.contains(where: { $0.streamId == stream.streamId && $0.start == program.start }) else { return }
        list.append(DVRRecording(
            id: UUID(),
            streamId: stream.streamId,
            channelName: ChannelNames.clean(stream.name),
            streamIcon: stream.streamIcon,
            archiveDays: max(stream.tvArchiveDuration ?? 7, 1),
            title: program.title.isEmpty ? "\(ChannelNames.clean(stream.name)) · \(XtreamAPI.epgDisplayFormatter.string(from: program.start))" : program.title,
            desc: program.desc,
            start: program.start,
            end: program.end))
        save(list)
    }

    static func remove(_ recording: DVRRecording) {
        save(all().filter { $0.id != recording.id })
    }

    static func isRecorded(streamId: Int, start: Date) -> Bool {
        all().contains { $0.streamId == streamId && $0.start == start }
    }

    private static func save(_ list: [DVRRecording]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        NotificationCenter.default.post(name: .dvrChanged, object: nil)
    }
}

extension Notification.Name {
    static let dvrChanged = Notification.Name("me.athion.prime.dvrChanged")
}
