import Foundation


final class XtreamAPI {
    static let shared = XtreamAPI()

    private let session: URLSession
    private let decoder = JSONDecoder()

    private var baseURL: String  { PrimeConfig.shared.xtreamServerURL }
    private var username: String { PrimeConfig.shared.xtreamUsername }
    private var password: String { PrimeConfig.shared.xtreamPassword }

    // EPG cache: streamId -> (entries, fetchTime)
    private var epgCache: [Int: (entries: [XtreamEPGEntry], fetched: Date)] = [:]
    private let epgCacheDuration: TimeInterval = 300 // 5 minutes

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
        guard let url = apiURL(action: "get_live_categories") else {
            throw XtreamError.invalidURL
        }
        return try await request(url)
    }

    // MARK: - Live Streams

    func getLiveStreams(categoryId: String? = nil) async throws -> [XtreamStream] {
        var extraParams: [URLQueryItem] = []
        if let categoryId {
            extraParams.append(URLQueryItem(name: "category_id", value: categoryId))
        }

        guard let url = apiURL(action: "get_live_streams", extraParams: extraParams) else {
            throw XtreamError.invalidURL
        }
        return try await request(url)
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
        // Check cache
        if let cached = epgCache[streamId], Date().timeIntervalSince(cached.fetched) < epgCacheDuration {
            return cached.entries
        }

        do {
            let entries = try await getEPG(streamId: streamId)
            epgCache[streamId] = (entries, Date())
            return entries
        } catch {
            // Empty result still degrades gracefully (UI shows "Live"), but log
            // so a 401/500 from the provider is diagnosable instead of silent.
            Log.error(.xtream, "EPG fetch failed for stream \(streamId): \(error)")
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
    /// `onBatch` is called on the main actor after each batch with the cumulative map.
    func fetchCurrentPrograms(
        streamIds: [Int],
        batchSize: Int = 10,
        onBatch: @MainActor @escaping ([Int: XtreamEPGEntry]) -> Void
    ) async {
        var cache: [Int: XtreamEPGEntry] = [:]
        for start in stride(from: 0, to: streamIds.count, by: batchSize) {
            if Task.isCancelled { return }
            let end = min(start + batchSize, streamIds.count)
            let batch = Array(streamIds[start..<end])

            await withTaskGroup(of: (Int, XtreamEPGEntry?).self) { group in
                for id in batch {
                    group.addTask {
                        let program = await self.getCurrentProgram(streamId: id)
                        return (id, program)
                    }
                }
                for await (id, program) in group {
                    if let program { cache[id] = program }
                }
            }

            if Task.isCancelled { return }
            let snapshot = cache
            await onBatch(snapshot)
        }
    }

    /// EPG timestamps are in UTC
    private static let epgDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    // MARK: - Stream URL

    func streamURL(for streamId: Int) -> URL? {
        var components = URLComponents(string: baseURL)
        components?.path = "/live/\(username)/\(password)/\(streamId).m3u8"
        return components?.url
    }
}
