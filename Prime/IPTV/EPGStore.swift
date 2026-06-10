import Foundation

/// The app's program guide, fed by ONE request: the provider's xmltv.php
/// dump (every channel, full day(s), now/next/later). This replaces the old
/// per-channel get_short_epg storm — ~800 requests in bursts that providers
/// answered with 502s. When a provider doesn't serve xmltv, the page falls
/// back to the per-channel path and merges results here, so every consumer
/// reads from one place either way.
final class EPGStore {

    static let shared = EPGStore()
    private init() {}

    /// XMLTV channel id -> programs sorted by start.
    private var byChannelId: [String: [LiveProgram]] = [:]
    /// streamId -> programs (resolved through epg_channel_id at register time,
    /// or merged directly by the fallback path).
    private var byStream: [Int: [LiveProgram]] = [:]
    private var streamToChannelId: [Int: String] = [:]

    private var lastRefresh: Date?
    private let refreshTTL: TimeInterval = 6 * 60 * 60
    private let lock = NSLock()
    private var inflight: Task<Bool, Never>?

    // MARK: - Registration

    /// Joins streams to guide channels. Call whenever a channel list loads;
    /// safe to call repeatedly.
    func register(streams: [XtreamStream]) {
        lock.lock()
        defer { lock.unlock() }
        for stream in streams {
            guard let cid = stream.epgChannelId, !cid.isEmpty else { continue }
            streamToChannelId[stream.streamId] = cid
            if let programs = byChannelId[cid] {
                byStream[stream.streamId] = programs
            }
        }
    }

    // MARK: - Refresh

    /// Fetches and parses the guide if stale. Concurrent callers share one
    /// fetch. Returns true when guide data is available (fresh or cached).
    @discardableResult
    func ensureFresh() async -> Bool {
        lock.lock()
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < refreshTTL, !byChannelId.isEmpty {
            lock.unlock()
            return true
        }
        if let inflight {
            lock.unlock()
            return await inflight.value
        }
        let task = Task<Bool, Never> { await self.refresh() }
        inflight = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        inflight = nil
        lock.unlock()
        return result
    }

    private func refresh() async -> Bool {
        guard let url = XtreamAPI.shared.xmltvURL(prevDays: 1, nextDays: 2) else { return false }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  !data.isEmpty else {
                Log.error(.xtream, "xmltv fetch failed: HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
                return false
            }
            Log.info(.xtream, "xmltv: \(data.count / 1024)KB downloaded, parsing…")
            let parsed = await Task.detached(priority: .userInitiated) {
                XMLTVParser.parse(data)
            }.value
            guard !parsed.isEmpty else {
                Log.error(.xtream, "xmltv parsed to zero channels")
                return false
            }

            lock.lock()
            byChannelId = parsed
            // Re-resolve every registered stream against the fresh data.
            for (streamId, cid) in streamToChannelId {
                if let programs = parsed[cid] { byStream[streamId] = programs }
            }
            lastRefresh = Date()
            let channels = parsed.count
            let programs = parsed.values.reduce(0) { $0 + $1.count }
            lock.unlock()
            Log.info(.xtream, "xmltv: \(programs) programs across \(channels) channels")
            return true
        } catch {
            Log.error(.xtream, "xmltv fetch failed: \(error)")
            return false
        }
    }

    /// Fallback merge from the per-channel get_short_epg path.
    func mergeFallback(streamId: Int, entries: [XtreamEPGEntry]) {
        let programs = entries.compactMap { entry -> LiveProgram? in
            guard let start = XtreamAPI.epgDateFormatter.date(from: entry.start),
                  let end = XtreamAPI.epgDateFormatter.date(from: entry.end) else { return nil }
            return LiveProgram(title: entry.decodedTitle, desc: entry.decodedDescription,
                               start: start, end: end)
        }.sorted { $0.start < $1.start }
        guard !programs.isEmpty else { return }
        lock.lock()
        byStream[streamId] = programs
        lock.unlock()
    }

    // MARK: - Lookup

    var hasData: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !byChannelId.isEmpty || !byStream.isEmpty
    }

    func programs(forStream streamId: Int) -> [LiveProgram] {
        lock.lock()
        defer { lock.unlock() }
        return byStream[streamId] ?? []
    }

    func current(forStream streamId: Int) -> LiveProgram? {
        programs(forStream: streamId).first { $0.isOnNow }
    }

    func nowNext(forStream streamId: Int) -> (now: LiveProgram?, next: LiveProgram?) {
        let programs = programs(forStream: streamId)
        let now = Date()
        guard let idx = programs.firstIndex(where: { $0.end > now }) else { return (nil, nil) }
        let first = programs[idx]
        if first.start <= now {
            let next = idx + 1 < programs.count ? programs[idx + 1] : nil
            return (first, next)
        }
        // Gap in the guide: nothing airing, `first` is upcoming.
        return (nil, first)
    }

    /// Programs overlapping a window — the guide grid's row query.
    func programs(forStream streamId: Int, overlapping range: ClosedRange<Date>) -> [LiveProgram] {
        programs(forStream: streamId).filter { $0.end > range.lowerBound && $0.start < range.upperBound }
    }

    /// Title search across every registered stream (the "find the game" path).
    func searchPrograms(query: String, limit: Int = 60) -> [(streamId: Int, program: LiveProgram)] {
        let q = query.lowercased()
        guard q.count >= 2 else { return [] }
        lock.lock()
        let snapshot = byStream
        lock.unlock()

        var results: [(streamId: Int, program: LiveProgram)] = []
        let horizon = Date().addingTimeInterval(-6 * 3600)
        for (streamId, programs) in snapshot {
            for program in programs where program.end > horizon {
                if program.title.lowercased().contains(q) {
                    results.append((streamId, program))
                }
            }
        }
        results.sort { a, b in
            // On-now first, then soonest.
            if a.program.isOnNow != b.program.isOnNow { return a.program.isOnNow }
            return a.program.start < b.program.start
        }
        return Array(results.prefix(limit))
    }
}

// MARK: - XMLTV parsing

/// Event-driven parser for the provider's xmltv dump. These files can run
/// tens of MB — XMLParser streams; we never materialize a DOM.
private final class XMLTVParser: NSObject, XMLParserDelegate {

    static func parse(_ data: Data) -> [String: [LiveProgram]] {
        let parser = XMLParser(data: data)
        let delegate = XMLTVParser()
        parser.delegate = delegate
        parser.parse()
        var result = delegate.programs
        for (key, value) in result {
            result[key] = value.sorted { $0.start < $1.start }
        }
        return result
    }

    private var programs: [String: [LiveProgram]] = [:]

    private var currentChannel: String?
    private var currentStart: Date?
    private var currentEnd: Date?
    private var currentTitle = ""
    private var currentDesc = ""
    private var inTitle = false
    private var inDesc = false
    private var inProgramme = false

    /// "20251224120000 +0000"
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss Z"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    /// Some panels omit the offset — treat as UTC.
    private static let dateFormatterNoZone: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return dateFormatter.date(from: raw)
            ?? dateFormatterNoZone.date(from: String(raw.prefix(14)))
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        switch name {
        case "programme":
            inProgramme = true
            currentChannel = attributes["channel"]
            currentStart = Self.parseDate(attributes["start"])
            currentEnd = Self.parseDate(attributes["stop"])
            currentTitle = ""
            currentDesc = ""
        case "title" where inProgramme: inTitle = true
        case "desc" where inProgramme:  inDesc = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTitle { currentTitle += string }
        else if inDesc { currentDesc += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "title": inTitle = false
        case "desc":  inDesc = false
        case "programme":
            inProgramme = false
            if let channel = currentChannel, let start = currentStart, let end = currentEnd, end > start {
                let title = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let desc = currentDesc.trimmingCharacters(in: .whitespacesAndNewlines)
                programs[channel, default: []].append(LiveProgram(
                    title: title.isEmpty ? "Untitled" : title,
                    desc: desc.isEmpty ? nil : desc,
                    start: start, end: end))
            }
        default: break
        }
    }
}
