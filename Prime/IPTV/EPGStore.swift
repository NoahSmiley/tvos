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
        guard let url = XtreamAPI.shared.xmltvURL() else { return false }
        // The dump covers the provider's ENTIRE catalog (tens of MB, tens of
        // thousands of channels). Stream it from disk and keep only channels
        // someone has registered interest in.
        lock.lock()
        let allowed = Set(streamToChannelId.values)
        lock.unlock()
        guard !allowed.isEmpty else { return false }

        // The provider 403s sporadically (anti-hammer, flaky edges) — the
        // same request succeeds moments later. Retry with backoff before
        // surrendering to the per-channel fallback.
        var request = URLRequest(url: url)
        request.setValue("okhttp/4.9.3", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120

        var fileURL: URL?
        for (attempt, delay) in [(1, 0.0), (2, 8.0), (3, 30.0)] {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            do {
                let (tempURL, response) = try await URLSession.shared.download(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                if (200...299).contains(code) {
                    fileURL = tempURL
                    break
                }
                try? FileManager.default.removeItem(at: tempURL)
                Log.error(.xtream, "xmltv attempt \(attempt): HTTP \(code)")
            } catch {
                Log.error(.xtream, "xmltv attempt \(attempt): \(error)")
            }
        }
        guard let fileURL else { return false }

        do {
            defer { try? FileManager.default.removeItem(at: fileURL) }
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
            Log.info(.xtream, "xmltv: \(size / 1_048_576)MB downloaded, parsing \(allowed.count) channels…")
            let parsed = await Task.detached(priority: .userInitiated) {
                XMLTVParser.parse(contentsOf: fileURL, allowedChannels: allowed)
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

    // MARK: - Targeted fetches

    /// Light path for small surfaces (Home's recents row): per-stream
    /// now/next via get_short_epg, no 90MB dump on app launch.
    func hydrate(streams: [XtreamStream]) async {
        register(streams: streams)
        await withTaskGroup(of: Void.self) { group in
            for stream in streams where programs(forStream: stream.streamId).isEmpty {
                group.addTask {
                    let entries = await XtreamAPI.shared.getCachedEPG(streamId: stream.streamId)
                    if !entries.isEmpty {
                        self.mergeFallback(streamId: stream.streamId, entries: entries)
                    }
                }
            }
        }
    }

    private var deepInFlight = Set<Int>()

    /// Deep multi-day listing for one channel (guide rows the dump missed).
    /// Returns true when new data landed.
    func fetchDeep(streamId: Int) async -> Bool {
        lock.lock()
        if deepInFlight.contains(streamId) {
            lock.unlock()
            return false
        }
        deepInFlight.insert(streamId)
        lock.unlock()
        defer {
            lock.lock()
            deepInFlight.remove(streamId)
            lock.unlock()
        }

        guard let entries = try? await XtreamAPI.shared.getFullEPG(streamId: streamId),
              !entries.isEmpty else { return false }
        mergeFallback(streamId: streamId, entries: entries)
        return true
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

    static func parse(contentsOf url: URL, allowedChannels: Set<String>) -> [String: [LiveProgram]] {
        guard let parser = XMLParser(contentsOf: url) else { return [:] }
        let delegate = XMLTVParser()
        delegate.allowed = allowedChannels
        parser.delegate = delegate
        parser.parse()
        var result = delegate.programs
        for (key, value) in result {
            result[key] = value.sorted { $0.start < $1.start }
        }
        return result
    }

    fileprivate var allowed: Set<String> = []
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
            // Skip programmes for channels nobody registered — the dump is
            // the provider's whole catalog and would swamp memory.
            guard let channel = attributes["channel"], allowed.contains(channel) else { return }
            inProgramme = true
            currentChannel = channel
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
