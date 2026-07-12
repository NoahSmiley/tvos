import Foundation


final class XtreamAPI {
    static let shared = XtreamAPI()

    private let session: URLSession
    private let decoder = JSONDecoder()

    private var baseURL: String  { PrimeConfig.shared.xtreamServerURL }
    private var username: String { PrimeConfig.shared.xtreamUsername }
    private var password: String { PrimeConfig.shared.xtreamPassword }

    // EPG cache: streamId -> (entries, fetchTime). Read/written from
    // task-group children running in parallel, so all access goes through
    // `cacheLock` — unsynchronized Dictionary mutation is undefined behavior.
    private var epgCache: [Int: (entries: [XtreamEPGEntry], fetched: Date)] = [:]
    private let epgCacheDuration: TimeInterval = 300 // 5 minutes
    /// Streams whose EPG fetch recently failed — don't hammer a 502ing
    /// provider with per-focus refetches.
    private var epgFailures: [Int: Date] = [:]
    private let epgFailureCooldown: TimeInterval = 120

    // Channel lists change ~daily; Home (recents) and the Live TV tab both
    // want them, often seconds apart. Key "" = the uncategorized full list.
    private var streamsCache: [String: (streams: [XtreamStream], fetched: Date)] = [:]
    private var categoriesCache: (categories: [XtreamCategory], fetched: Date)?
    private let listCacheDuration: TimeInterval = 15 * 60

    private let cacheLock = NSLock()

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config)
    }

    // MARK: - URL Building

    private func apiURL(action: String? = nil, extraParams: [URLQueryItem] = []) -> URL? {
        var components = URLComponents(string: baseURL)
        components?.path = "/player_api.php"

        var queryItems = [
            URLQueryItem(name: "username", value: username),
            URLQueryItem(name: "password", value: password)
        ]

        if let action {
            queryItems.append(URLQueryItem(name: "action", value: action))
        }

        queryItems.append(contentsOf: extraParams)
        components?.queryItems = queryItems

        return components?.url
    }

    // MARK: - Generic Request

    private func request<T: Decodable>(_ url: URL) async throws -> T {
        let (data, response) = try await session.data(from: url)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw XtreamError.invalidResponse
        }

        // Distinguish auth failures so callers can prompt re-configuration,
        // matching JellyfinAPI's behaviour (previously all mapped to httpError).
        switch httpResponse.statusCode {
        case 200...299: break
        case 401:       throw XtreamError.unauthorized
        case 403:       throw XtreamError.forbidden
        default:        throw XtreamError.httpError(statusCode: httpResponse.statusCode)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw XtreamError.decodingError(error)
        }
    }

    // MARK: - Categories

    func getCategories() async throws -> [XtreamCategory] {
        cacheLock.lock()
        let cached = categoriesCache
        cacheLock.unlock()
        if let cached, Date().timeIntervalSince(cached.fetched) < listCacheDuration {
            return cached.categories
        }

        guard let url = apiURL(action: "get_live_categories") else {
            throw XtreamError.invalidURL
        }
        let categories: [XtreamCategory] = try await request(url)
        cacheLock.lock()
        categoriesCache = (categories, Date())
        cacheLock.unlock()
        return categories
    }

    // MARK: - Live Streams

    /// Whatever full-catalog snapshot is in memory, fresh or stale — for
    /// instant feed-variant lookups in the live player (no network on tune).
    func cachedCatalog() -> [XtreamStream] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return streamsCache[""]?.streams ?? []
    }

    func getLiveStreams(categoryId: String? = nil) async throws -> [XtreamStream] {
        let cacheKey = categoryId ?? ""
        cacheLock.lock()
        let cached = streamsCache[cacheKey]
        cacheLock.unlock()
        if let cached, Date().timeIntervalSince(cached.fetched) < listCacheDuration {
            return cached.streams
        }

        var extraParams: [URLQueryItem] = []
        if let categoryId {
            extraParams.append(URLQueryItem(name: "category_id", value: categoryId))
        }

        guard let url = apiURL(action: "get_live_streams", extraParams: extraParams) else {
            throw XtreamError.invalidURL
        }
        let streams: [XtreamStream] = try await request(url)
        cacheLock.lock()
        streamsCache[cacheKey] = (streams, Date())
        cacheLock.unlock()
        return streams
    }

    // MARK: - EPG

    func getEPG(streamId: Int) async throws -> [XtreamEPGEntry] {
        let extraParams = [
            URLQueryItem(name: "stream_id", value: "\(streamId)"),
            URLQueryItem(name: "limit", value: "4")
        ]

        guard let url = apiURL(action: "get_short_epg", extraParams: extraParams) else {
            throw XtreamError.invalidURL
        }

        let response: XtreamEPGResponse = try await request(url)
        return response.epgListings
    }

    /// Gets EPG with caching
    func getCachedEPG(streamId: Int) async -> [XtreamEPGEntry] {
        cacheLock.lock()
        let cached = epgCache[streamId]
        let failedAt = epgFailures[streamId]
        cacheLock.unlock()
        if let cached, Date().timeIntervalSince(cached.fetched) < epgCacheDuration {
            return cached.entries
        }
        if let failedAt, Date().timeIntervalSince(failedAt) < epgFailureCooldown {
            return []
        }

        do {
            let entries = try await getEPG(streamId: streamId)
            cacheLock.lock()
            epgCache[streamId] = (entries, Date())
            epgFailures[streamId] = nil
            cacheLock.unlock()
            return entries
        } catch {
            // Empty result still degrades gracefully (UI shows "Live"), but log
            // so a 401/500 from the provider is diagnosable instead of silent.
            Log.error(.xtream, "EPG fetch failed for stream \(streamId): \(error)")
            cacheLock.lock()
            epgFailures[streamId] = Date()
            cacheLock.unlock()
            return []
        }
    }

    /// Gets the currently airing program for a stream
    func getCurrentProgram(streamId: Int) async -> XtreamEPGEntry? {
        let entries = await getCachedEPG(streamId: streamId)
        let now = Date()

        return entries.first { entry in
            guard let start = Self.epgDateFormatter.date(from: entry.start),
                  let end = Self.epgDateFormatter.date(from: entry.end) else { return false }
            return now >= start && now < end
        }
    }

    /// Fetches current programs for many streams in parallel batches.
    /// `onBatch` is called on the main actor after each batch with ONLY that
    /// batch's results — never the cumulative map. Callers apply each delta
    /// to the cards it names; re-broadcasting the whole map made EPG load
    /// O(cards × batches) across the page.
    func fetchCurrentPrograms(
        streamIds: [Int],
        batchSize: Int = 10,
        onBatch: @MainActor @escaping ([Int: XtreamEPGEntry]) -> Void
    ) async {
        for start in stride(from: 0, to: streamIds.count, by: batchSize) {
            if Task.isCancelled { return }
            let end = min(start + batchSize, streamIds.count)
            let batch = Array(streamIds[start..<end])

            var delta: [Int: XtreamEPGEntry] = [:]
            await withTaskGroup(of: (Int, XtreamEPGEntry?).self) { group in
                for id in batch {
                    group.addTask {
                        let program = await self.getCurrentProgram(streamId: id)
                        return (id, program)
                    }
                }
                for await (id, program) in group {
                    if let program { delta[id] = program }
                }
            }

            if Task.isCancelled { return }
            if !delta.isEmpty { await onBatch(delta) }
            // Breathe between batches — full-speed bursts of hundreds of
            // requests are exactly what makes providers start 502ing.
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
    }

    /// EPG timestamps are in UTC. Shared app-wide — DateFormatter construction
    /// is expensive and these get hit per card per EPG update.
    static let epgDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    /// "8:30pm" — the card-facing rendering of EPG start times.
    static let epgDisplayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    // MARK: - Stream URL

    func streamURL(for streamId: Int) -> URL? {
        var components = URLComponents(string: baseURL)
        components?.path = "/live/\(username)/\(password)/\(streamId).m3u8"
        return components?.url
    }

    // MARK: - XMLTV (whole-guide dump)

    /// NOTE: no prev_days/next_days params — this provider 403s the request
    /// the moment they're present (verified empirically; bare URL returns
    /// the full dump).
    func xmltvURL() -> URL? {
        var components = URLComponents(string: baseURL)
        components?.path = "/xmltv.php"
        components?.queryItems = [
            URLQueryItem(name: "username", value: username),
            URLQueryItem(name: "password", value: password)
        ]
        return components?.url
    }

    /// Full multi-day listing for one channel (get_simple_data_table) —
    /// the deep on-demand source the guide uses for rows the bulk dump
    /// didn't cover. Same response shape as get_short_epg.
    func getFullEPG(streamId: Int) async throws -> [XtreamEPGEntry] {
        let extraParams = [URLQueryItem(name: "stream_id", value: "\(streamId)")]
        guard let url = apiURL(action: "get_simple_data_table", extraParams: extraParams) else {
            throw XtreamError.invalidURL
        }
        let response: XtreamEPGResponse = try await request(url)
        return response.epgListings
    }

    // MARK: - Account handshake

    struct AccountInfo {
        let status: String?
        let expires: Date?
        let activeConnections: Int?
        let maxConnections: Int?
        let serverTimeZone: TimeZone?
    }

    /// Provider timezone, learned from the handshake — timeshift start times
    /// are interpreted in the SERVER's clock, not the viewer's. UTC until known.
    private(set) var serverTimeZone: TimeZone = TimeZone(identifier: "UTC") ?? .current

    /// Bare player_api call (no action): account status + server info.
    func fetchAccountInfo() async -> AccountInfo? {
        guard let url = apiURL() else { return nil }
        do {
            let (data, _) = try await session.data(from: url)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let user = root["user_info"] as? [String: Any]
            let server = root["server_info"] as? [String: Any]

            func lenientInt(_ value: Any?) -> Int? {
                if let i = value as? Int { return i }
                if let s = value as? String { return Int(s) }
                return nil
            }

            var expires: Date?
            if let ts = lenientInt(user?["exp_date"]) { expires = Date(timeIntervalSince1970: TimeInterval(ts)) }
            var tz: TimeZone?
            if let name = server?["timezone"] as? String { tz = TimeZone(identifier: name) }
            if let tz { serverTimeZone = tz }

            return AccountInfo(
                status: user?["status"] as? String,
                expires: expires,
                activeConnections: lenientInt(user?["active_cons"]),
                maxConnections: lenientInt(user?["max_connections"]),
                serverTimeZone: tz
            )
        } catch {
            Log.error(.xtream, "account info failed: \(error)")
            return nil
        }
    }

    // MARK: - Catch-up / timeshift

    /// Plays an archived program: /timeshift/{u}/{p}/{minutes}/{start}/{id}.m3u8
    /// with `start` formatted as yyyy-MM-dd:HH-mm in the PROVIDER's timezone.
    func timeshiftURL(streamId: Int, start: Date, durationMinutes: Int) -> URL? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd:HH-mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = serverTimeZone
        let startString = f.string(from: start)
        var components = URLComponents(string: baseURL)
        components?.path = "/timeshift/\(username)/\(password)/\(durationMinutes)/\(startString)/\(streamId).m3u8"
        return components?.url
    }
}

// MARK: - Recent Channels

/// Snapshots of recently played channels (name/id/icon), persisted so Home
/// can render its Live TV row instantly — without downloading the provider's
/// entire stream list (commonly thousands of entries) just to resolve ten ids.
enum RecentChannels {

    private static let maxCount = 10

    static func record(_ stream: XtreamStream) {
        var streams = load().filter { $0.streamId != stream.streamId }
        streams.insert(stream, at: 0)
        streams = Array(streams.prefix(maxCount))
        if let data = try? JSONEncoder().encode(streams) {
            UserDefaults.standard.set(data, forKey: PrimeKeys.recentChannelData)
        }
        // The id list stays in sync for anything keying off bare ids.
        UserDefaults.standard.set(streams.map(\.streamId), forKey: PrimeKeys.recentChannels)
    }

    static func load() -> [XtreamStream] {
        guard let data = UserDefaults.standard.data(forKey: PrimeKeys.recentChannelData),
              let streams = try? JSONDecoder().decode([XtreamStream].self, from: data) else { return [] }
        return streams
    }
}

// MARK: - Channel Lineup

/// Curates the provider's firehose (~thousands of channels) down to the
/// YouTube TV lineup (base plan + linear add-on networks like NFL RedZone),
/// minus Spanish/Filipino-language feeds. Exclusions always win.
enum ChannelLineup {

    /// Language/region feeds excluded even when a pattern would match.
    private static let excluded: [String] = [
        "DEPORTES", "ESPANOL", "ESPAÑOL", "LATINO", "TELEMUNDO", "UNIVISION",
        "UNIMAS", "UNIMÁS", "GALAVISION", "GALAVISIÓN", "TUDN", "ESTRELLA",
        "MEXICANO", "UNIVERSO", "TR3S", "BANDAMAX", "TELEHIT", "TLNOVELAS",
        "DE PELICULA", "DE PELÍCULA", "FOROTV", "PASIONES", "CINELATINO",
        "WAPA", "FILIPINO", "PINOY", "GMA ", "TFC", "CINE SONY", "AZTECA",
        "CARACOL", "RCN", "ANTENA 3", "NTN 24", "TYC", "VAULT", "ARCHIVES"
    ]

    /// EXACT national-feed names only (audited against the provider's real
    /// catalog). Prefix matching is gone — it dragged in 25 markets of
    /// affiliates, every regional sports network, nine beIN feeds, and the
    /// full premium-multiplex flood. One New York affiliate represents each
    /// broadcaster.
    private static let exact: Set<String> = [
        "ABC", "ABC WABC NEW YORK", "ABC NEWS", "ABC NEWS LIVE", "ABC LOCALISH",
        "A&E", "ACC NETWORK", "ACCN", "ADULT SWIM", "AMC", "ANIMAL PLANET",
        "BBC AMERICA", "BBC NEWS", "BBC WORLD NEWS", "BET", "BET HER",
        "BIG TEN NETWORK", "BTN", "BOUNCE", "BRAVO",
        "C-SPAN", "C-SPAN 1", "C-SPAN 2", "C-SPAN 3", "C-SPAN2", "CSPAN",
        "CARTOON NETWORK", "CBS", "CBS WCBS NEW YORK", "CBS NEWS",
        "CBS SPORTS NETWORK", "CMT", "CNBC", "CNN", "COMEDY CENTRAL",
        "COURT TV", "COZI TV", "CW WPIX NEW YORK", "THE CW", "CW", "DABL",
        "DISCOVERY", "DISCOVERY CHANNEL", "DISCOVERY TURBO",
        "DISNEY CHANNEL", "DISNEY JR", "DISNEY JUNIOR", "DISNEY XD", "E!",
        "ESPN", "ESPN 2", "ESPN2", "ESPN U", "ESPNU", "ESPNEWS", "ESPN NEWS",
        "FANDUEL TV", "FOOD NETWORK", "FOX", "FOX WNYW NEW YORK",
        "FOX BUSINESS", "FOX BUSINESS NETWORK", "FOX NEWS", "FOX NEWS CHANNEL",
        "FOX SOUL", "FOX WEATHER", "FOX SPORTS 1", "FOX SPORTS 2", "FS1", "FS2",
        "FOX SOCCER", "FOX SOCCER PLUS", "FREEFORM", "FX", "FXM", "FXX", "FYI",
        "GOLF CHANNEL", "GREAT AMERICAN FAMILY", "GSN", "GAME SHOW NETWORK",
        "HALLMARK", "HALLMARK CHANNEL", "HALLMARK FAMILY", "HALLMARK MYSTERY",
        "HBO", "HBO 2", "HBO2", "CINEMAX", "HGTV", "HISTORY", "HISTORY CHANNEL",
        "HLN", "HSN", "ID", "IFC", "INVESTIGATION DISCOVERY", "ION",
        "LIFETIME", "LMN", "LAW & CRIME", "MAGNOLIA NETWORK", "MGM+", "MGM PLUS",
        "MOTORTREND", "MOTOR TREND", "MSNBC", "MS NOW",
        "MTV", "MTV2", "MTV 2", "MTV CLASSIC",
        "NAT GEO", "NATIONAL GEOGRAPHIC", "NAT GEO WILD", "NATGEO WILD",
        "NBA TV", "NBC WNBC NEW YORK", "NBC NEWS NOW", "NEWSMAX", "NEWSNATION",
        "NFL NETWORK", "NFL REDZONE", "NFL RED ZONE", "REDZONE", "RED ZONE",
        "NICKELODEON", "NICK JR", "NICK JR.", "NICKTOONS", "NICK TOONS",
        "TEENNICK", "TEEN NICK", "OUTSIDE TV", "OWN", "OXYGEN",
        "OXYGEN TRUE CRIME", "PARAMOUNT NETWORK", "PARAMOUNT+",
        "PBS", "PBS WNET NEW YORK",
        "POP", "QVC", "SEC NETWORK", "SHOWTIME", "SHOWTIME 2",
        "SMITHSONIAN CHANNEL", "SMITHSONIAN", "SPORTSGRID", "STADIUM",
        "STARZ", "STARZ ENCORE", "SUNDANCE", "SUNDANCETV", "SYFY", "TBS", "TCM",
        "TENNIS", "TENNIS CHANNEL", "TLC", "TNT", "TRAVEL CHANNEL",
        "TRUTV", "TRU TV", "TV LAND", "TVLAND", "USA", "USA NETWORK", "VH1",
        "VICE", "VICE TV", "WE TV", "WETV", "THE WEATHER CHANNEL",
        "WEATHER CHANNEL", "BEIN SPORTS", "BEIN SPORTS XTRA",
        "BEIN SPORTS ENGLISH 1", "BEIN SPORTS ENGLISH 2",
        "WILLOW CRICKET", "WILLOW CRICKET EXTRA", "MYNETWORKTV"
    ]

    /// The 50 US states + DC, as they appear in provider affiliate names
    /// ("ABC ALABAMA", "CBS DISTRICT OF COLUMBIA"). The provider carries a
    /// full per-state affiliate set for each broadcast network; collapsing
    /// "<NETWORK> <STATE>" to just "<NETWORK>" lets one whitelist entry cover
    /// all of them instead of 50 rows flooding the lineup.
    private static let states: [String] = [
        "ALABAMA", "ALASKA", "ARIZONA", "ARKANSAS", "CALIFORNIA", "COLORADO",
        "CONNECTICUT", "DELAWARE", "DISTRICT OF COLUMBIA", "FLORIDA", "GEORGIA",
        "HAWAII", "IDAHO", "ILLINOIS", "INDIANA", "IOWA", "KANSAS", "KENTUCKY",
        "LOUISIANA", "MAINE", "MARYLAND", "MASSACHUSETTS", "MASSACHUSETTES",
        "MICHIGAN", "MINNESOTA", "MISSISSIPPI", "MISSOURI", "MONTANA",
        "NEBRASKA", "NEVADA", "NEW HAMPSHIRE", "NEW JERSEY", "NEW MEXICO",
        "NEW YORK", "NORTH CAROLINA", "NORTH DAKOTA", "OHIO", "OKLAHOMA",
        "OREGON", "PENNSYLVANIA", "RHODE ISLAND", "SOUTH CAROLINA",
        "SOUTH DAKOTA", "TENNESSEE", "TEXAS", "UTAH", "VERMONT", "VIRGINIA",
        "WASHINGTON", "WEST VIRGINIA", "WISCONSIN", "WYOMING"
    ]

    /// Strips a trailing US-state qualifier so per-market affiliate feeds
    /// collapse onto their national network name. "ABC ALABAMA" -> "ABC".
    /// Only strips when a network name remains, so a channel literally named
    /// after a state isn't blanked.
    static func collapseAffiliate(_ base: String) -> String {
        let upper = base.uppercased()
        for state in states where upper.hasSuffix(" " + state) {
            let head = String(upper.dropLast(state.count + 1)).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty { return head }
        }
        return upper
    }

    static func isIncluded(_ providerName: String) -> Bool {
        let base = ChannelNames.base(providerName).uppercased()
        guard !base.isEmpty else { return false }
        for bad in excluded where base.contains(bad) { return false }
        if exact.contains(base) { return true }
        // Per-state affiliate ("ABC OHIO") collapses to its network ("ABC").
        return exact.contains(collapseAffiliate(base))
    }

    /// Exclusion-only test for feed variants: a channel's 4K/FHD siblings
    /// aren't in the exact whitelist (only one name per channel is), but a
    /// variant must never resurrect an excluded market either.
    static func isExcludedName(_ providerName: String) -> Bool {
        let base = ChannelNames.base(providerName).uppercased()
        for bad in excluded where base.contains(bad) { return true }
        return false
    }
}

// MARK: - Channel Names

/// Channel-name cleanup shared by Home and Live TV — provider names carry
/// "US| " prefixes, quality suffixes, and unicode superscript junk. The
/// character sets and acronym tables are built once; these run for every
/// card on every page build.
enum ChannelNames {

    private static let junkChars = CharacterSet(charactersIn: "ᴴᴰᴿᴬᵂ⁶⁰ᶠᵖˢᶜᶦᵗʸ")
    private static let acronyms: Set<String> = [
        "ESPN", "NBC", "CBS", "ABC", "FOX", "CNN", "MSNBC", "TNT",
        "TBS", "AMC", "BET", "MTV", "VH1", "USA", "HGTV", "NESN",
        "CNBC", "CSPAN", "BBC", "HBO", "MAX", "FX", "FXX", "SEC"
    ]
    private static let baseTags = [
        " UHD/4K+", " UHD/4K", " UHD", " 4K+", " 4K", " FHD", " HD",
        " SD", " WEST", " EAST", " PLUS", " (bk)", " (EVENT ONLY)", " N (ES)"
    ]

    /// Display name: prefix/suffix/junk stripped, title-cased.
    static func clean(_ name: String) -> String {
        var clean = name
        // Remove country prefix
        if let pipeRange = clean.range(of: "| ") {
            let prefix = String(clean[clean.startIndex..<pipeRange.lowerBound])
            if prefix.count <= 4 { clean = String(clean[pipeRange.upperBound...]) }
        }
        if let pipeRange = clean.range(of: "|") {
            let prefix = String(clean[clean.startIndex..<pipeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            if prefix.count <= 4 && prefix == prefix.uppercased() {
                clean = String(clean[pipeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        // Strip quality suffixes
        for suffix in [" UHD", " FHD", " HD", " SD"] {
            if clean.uppercased().hasSuffix(suffix) {
                clean = String(clean.dropLast(suffix.count))
            }
        }
        clean = String(clean.unicodeScalars.filter { !junkChars.contains($0) })
        clean = clean.trimmingCharacters(in: .whitespaces)
        while clean.hasSuffix("-") || clean.hasSuffix(" -") {
            clean = String(clean.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return titleCase(clean.isEmpty ? name : clean)
    }

    /// Grouping key: variants of the same channel ("ESPN HD", "ESPN 4K",
    /// "ESPN WEST") collapse to one base name.
    static func base(_ name: String) -> String {
        var clean = name
        if let pipeRange = clean.range(of: "| ") {
            let prefix = String(clean[clean.startIndex..<pipeRange.lowerBound])
            if prefix.count <= 4 { clean = String(clean[pipeRange.upperBound...]) }
        }
        for tag in baseTags {
            clean = clean.replacingOccurrences(of: tag, with: "", options: .caseInsensitive)
        }
        clean = String(clean.unicodeScalars.filter { !junkChars.contains($0) })
        clean = clean.trimmingCharacters(in: .whitespaces)
        while clean.hasSuffix("-") || clean.hasSuffix("/") {
            clean = String(clean.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return clean.isEmpty ? name : clean
    }

    private static func titleCase(_ str: String) -> String {
        guard str == str.uppercased(), str.count > 3 else { return str }
        return str.split(separator: " ").map { word in
            let w = String(word)
            if w.count <= 3 || acronyms.contains(w) { return w }
            if w.count <= 4 && w.rangeOfCharacter(from: .decimalDigits) != nil { return w }
            return w.prefix(1).uppercased() + w.dropFirst().lowercased()
        }.joined(separator: " ")
    }
}
