import Foundation

final class JellyfinAPI {

    static let shared = JellyfinAPI()

    private(set) var accessToken: String?
    private(set) var userId: String?

    /// LAN reachability — probed once at launch via `probeLanReachability()`.
    private(set) var lanIsReachable = false

    private let deviceId: String
    private let deviceName = "Prime tvOS"
    private let clientName = "Athion Prime"
    private let clientVersion = "1.0.0"

    private let session: URLSession
    private let decoder: JSONDecoder

    private init() {
        let defaults = UserDefaults.standard
        deviceId = defaults.string(forKey: PrimeKeys.deviceId) ?? {
            let id = UUID().uuidString
            defaults.set(id, forKey: PrimeKeys.deviceId)
            return id
        }()

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config)
        decoder = JSONDecoder()

        accessToken = Keychain.string(for: PrimeKeys.jellyfinToken)
        userId = defaults.string(forKey: PrimeKeys.jellyfinUserId)
    }

    var serverURL: URL? { PrimeConfig.shared.jellyfinServerURL }

    var isAuthenticated: Bool {
        serverURL != nil && accessToken != nil && userId != nil
    }

    /// Auto-login on launch using credentials from PrimeConfig.
    func autoLogin() async {
        accessToken = nil
        userId = nil
        librariesCache = nil

        let username = PrimeConfig.shared.jellyfinUsername
        let password = PrimeConfig.shared.jellyfinPassword
        guard !username.isEmpty else {
            Log.info(.jellyfin, "No username configured — skipping auto-login")
            return
        }

        do {
            let user = try await authenticate(username: username, password: password)
            Log.info(.jellyfin, "Auto-login succeeded as \(user.name)")
        } catch {
            Log.error(.jellyfin, "Auto-login failed: \(error)")
        }
    }

    /// When the LAN reachability probe last ran. Used to re-probe before
    /// playback if the cached result is stale (network may have changed since
    /// launch — e.g. user left the house, dropped to cellular hotspot).
    private var lanProbedAt: Date?
    private let lanProbeTTL: TimeInterval = 30

    /// Probe the configured LAN host. Result cached for `lanProbeTTL` seconds so
    /// a network change mid-session doesn't keep us pointed at an unreachable
    /// LAN host (which previously produced silent stream failures).
    func probeLanReachability(force: Bool = false) async {
        if !force, let probedAt = lanProbedAt,
           Date().timeIntervalSince(probedAt) < lanProbeTTL {
            return
        }

        guard let lan = PrimeConfig.shared.jellyfinLanURL else {
            lanIsReachable = false
            lanProbedAt = Date()
            return
        }

        var request = URLRequest(url: lan.appendingPathComponent("System/Ping"))
        request.timeoutInterval = 1.5
        request.httpMethod = "GET"

        // Two attempts: the Apple TV NIC wakes from power-save slowly, and a
        // single missed 1.5s ping used to silently cap the entire session at
        // remote quality.
        lanIsReachable = false
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
            if let (_, response) = try? await session.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                lanIsReachable = true
                break
            }
        }
        lanProbedAt = Date()
        Log.info(.jellyfin, "LAN reachable: \(lanIsReachable)")
    }

    // MARK: - Auth Header

    private var authHeader: String {
        var header = "MediaBrowser Client=\"\(clientName)\", Device=\"\(deviceName)\", DeviceId=\"\(deviceId)\", Version=\"\(clientVersion)\""
        if let token = accessToken {
            header += ", Token=\"\(token)\""
        }
        return header
    }

    // MARK: - URL Building

    private func buildURL(path: String) -> URL? {
        guard let serverURL else { return nil }
        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return serverURL.appendingPathComponent(cleanPath)
    }

    // MARK: - Authenticate

    private func authenticate(username: String, password: String) async throws -> JellyfinUser {
        guard let url = buildURL(path: "Users/AuthenticateByName") else {
            throw JellyfinError.notConfigured
        }

        Log.info(.jellyfin, "POST \(Log.url(url))")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authHeader, forHTTPHeaderField: "X-Emby-Authorization")

        let body: [String: String] = ["Username": username, "Pw": password]
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.networkError
        }

        Log.info(.jellyfin, "Auth response: \(http.statusCode)")

        guard http.statusCode == 200 else {
            throw JellyfinError.authenticationFailed
        }

        let authResponse = try decoder.decode(JellyfinAuthResponse.self, from: data)
        accessToken = authResponse.accessToken
        userId = authResponse.user.id

        // Token is a long-lived credential → Keychain, not UserDefaults.
        Keychain.set(accessToken, for: PrimeKeys.jellyfinToken)
        UserDefaults.standard.set(userId, forKey: PrimeKeys.jellyfinUserId)

        return authResponse.user
    }

    // MARK: - Libraries

    /// The library set is static for a signed-in session; Home re-derives the
    /// same movie/tv ids on every load (and retry), so one fetch suffices.
    private var librariesCache: [JellyfinLibrary]?

    func getLibraries() async throws -> [JellyfinLibrary] {
        if let librariesCache { return librariesCache }
        guard let userId else { throw JellyfinError.notConfigured }
        let data = try await get(path: "Users/\(userId)/Views")
        let response = try decoder.decode(JellyfinLibraryResponse.self, from: data)
        librariesCache = response.items
        return response.items
    }

    // MARK: - Items

    func getLatestItems(parentId: String? = nil, limit: Int = 16) async throws -> [JellyfinItem] {
        guard let userId else { throw JellyfinError.notConfigured }
        var params: [String: String] = [
            "Limit": "\(limit)",
            "Fields": "Overview,Genres,People,MediaStreams,Chapters",
            "EnableImageTypes": "Primary,Backdrop",
            "ImageTypeLimit": "1"
        ]
        if let parentId { params["ParentId"] = parentId }

        let data = try await get(path: "Users/\(userId)/Items/Latest", queryItems: params)
        return try decoder.decode([JellyfinItem].self, from: data)
    }

    func getResumeItems(limit: Int = 12) async throws -> [JellyfinItem] {
        guard let userId else { throw JellyfinError.notConfigured }
        let params: [String: String] = [
            "Limit": "\(limit)",
            "Fields": "Overview,Genres,MediaStreams,Chapters",
            "EnableImageTypes": "Primary,Backdrop",
            "MediaTypes": "Video"
        ]
        let data = try await get(path: "Users/\(userId)/Items/Resume", queryItems: params)
        let response = try decoder.decode(JellyfinItemsResponse.self, from: data)
        return response.items
    }

    func getItems(
        parentId: String? = nil,
        includeItemTypes: String? = nil,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending",
        startIndex: Int = 0,
        limit: Int = 50,
        searchTerm: String? = nil,
        genres: String? = nil
    ) async throws -> JellyfinItemsResponse {
        guard let userId else { throw JellyfinError.notConfigured }
        var params: [String: String] = [
            "SortBy": sortBy,
            "SortOrder": sortOrder,
            "StartIndex": "\(startIndex)",
            "Limit": "\(limit)",
            "Recursive": "true",
            "Fields": "Overview,Genres,People,MediaStreams,Chapters",
            "EnableImageTypes": "Primary,Backdrop",
            "ImageTypeLimit": "1"
        ]
        if let parentId { params["ParentId"] = parentId }
        if let types = includeItemTypes { params["IncludeItemTypes"] = types }
        if let term = searchTerm { params["SearchTerm"] = term }
        if let genres { params["Genres"] = genres }

        let data = try await get(path: "Users/\(userId)/Items", queryItems: params)
        return try decoder.decode(JellyfinItemsResponse.self, from: data)
    }

    func getItem(id: String) async throws -> JellyfinItem {
        guard let userId else { throw JellyfinError.notConfigured }
        let data = try await get(
            path: "Users/\(userId)/Items/\(id)",
            queryItems: ["Fields": "Overview,Genres,People,MediaStreams,Chapters"]
        )
        return try decoder.decode(JellyfinItem.self, from: data)
    }

    func getSeasons(seriesId: String) async throws -> [JellyfinItem] {
        guard let userId else { throw JellyfinError.notConfigured }
        let data = try await get(path: "Shows/\(seriesId)/Seasons", queryItems: ["UserId": userId])
        let response = try decoder.decode(JellyfinItemsResponse.self, from: data)
        return response.items
    }

    func getEpisodes(seriesId: String, seasonId: String) async throws -> [JellyfinItem] {
        guard let userId else { throw JellyfinError.notConfigured }
        let params: [String: String] = [
            "UserId": userId,
            "SeasonId": seasonId,
            "Fields": "Overview,MediaStreams,Chapters"
        ]
        let data = try await get(path: "Shows/\(seriesId)/Episodes", queryItems: params)
        let response = try decoder.decode(JellyfinItemsResponse.self, from: data)
        return response.items
    }

    /// Returns the episode the user should play next: their resume episode if
    /// any, otherwise the first unwatched episode after their last-played one.
    /// Returns nil if the series has no episodes or every episode is watched.
    func getNextUp(seriesId: String) async throws -> JellyfinItem? {
        guard let userId else { throw JellyfinError.notConfigured }
        let params: [String: String] = [
            "UserId": userId,
            "SeriesId": seriesId,
            "Limit": "1",
            "Fields": "Overview,MediaStreams,Chapters"
        ]
        let data = try await get(path: "Shows/NextUp", queryItems: params)
        let response = try decoder.decode(JellyfinItemsResponse.self, from: data)
        return response.items.first
    }

    /// Returns the very first episode of the series (S01E01), used as fallback
    /// when NextUp returns nothing — e.g. a brand-new series with no NextUp yet.
    func getFirstEpisode(seriesId: String) async throws -> JellyfinItem? {
        guard let userId else { throw JellyfinError.notConfigured }
        let params: [String: String] = [
            "UserId": userId,
            "Limit": "1",
            "Fields": "Overview,MediaStreams,Chapters"
        ]
        let data = try await get(path: "Shows/\(seriesId)/Episodes", queryItems: params)
        let response = try decoder.decode(JellyfinItemsResponse.self, from: data)
        return response.items.first
    }

    // MARK: - Playback

    /// Base URL used for streaming. Prefers the LAN host when actually reachable
    /// (probed at launch); otherwise the configured remote `serverURL`.
    private var streamBaseURL: URL? {
        if lanIsReachable, let lan = PrimeConfig.shared.jellyfinLanURL {
            return lan
        }
        return serverURL
    }

    /// HLS remux/transcode — adapts quality based on whether we're streaming over LAN.
    /// LAN: full 4K remux (no re-encoding). Remote: respects quality setting.
    private func getHLSRemuxURL(itemId: String) -> URL? {
        guard let token = accessToken, let base = streamBaseURL else { return nil }

        let isLocal = lanIsReachable
        let quality = RemoteStreamQuality.current
        let bitrate = isLocal ? 200_000_000 : quality.maxBitrate
        Log.info(.jellyfin, "stream path: \(isLocal ? "LAN remux" : "remote (\(quality.title))")")

        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.path = "/Videos/\(itemId)/master.m3u8"
        var queryItems = [
            URLQueryItem(name: "MediaSourceId", value: itemId),
            URLQueryItem(name: "VideoCodec", value: "hevc,h264"),
            URLQueryItem(name: "AudioCodec", value: "eac3,ac3,aac"),
            URLQueryItem(name: "Container", value: "mp4,ts"),
            URLQueryItem(name: "SegmentContainer", value: "mp4"),
            URLQueryItem(name: "SegmentLength", value: "6"),
            URLQueryItem(name: "TranscodingMaxAudioChannels", value: "8"),
            URLQueryItem(name: "MaxStreamingBitrate", value: "\(bitrate)"),
            URLQueryItem(name: "VideoBitrate", value: "\(bitrate)"),
            URLQueryItem(name: "SubtitleMethod", value: "Hls"),
            URLQueryItem(name: "api_key", value: token)
        ]

        if !isLocal, let maxWidth = quality.maxWidth {
            queryItems.append(URLQueryItem(name: "MaxWidth", value: "\(maxWidth)"))
        }

        components?.queryItems = queryItems
        return components?.url
    }

    /// Returns the best playback URL via the real Jellyfin handshake.
    ///
    /// PlaybackInfo + a device profile that declares what the Apple TV 4K
    /// actually decodes — HEVC Main10, HDR10, HLG, Dolby Vision, Atmos —
    /// so the server stream-copies the original bitstream instead of
    /// tone-mapping HDR to 8-bit SDR at a capped bitrate (which is what it
    /// does for any range it thinks the client can't handle). Falls back
    /// to the legacy URL builder if the handshake fails.
    func playbackURL(itemId: String) async -> URL? {
        await probeLanReachability()
        if let url = await negotiatedPlaybackURL(itemId: itemId) { return url }
        return getHLSRemuxURL(itemId: itemId)
    }

    /// What this client can genuinely direct-play. The CodecProfile range
    /// conditions are the part that stops the SDR tonemap.
    private static let deviceProfile: [String: Any] = [
        "Name": "Prime tvOS",
        "MaxStreamingBitrate": 200_000_000,
        "MaxStaticBitrate": 200_000_000,
        "DirectPlayProfiles": [
            ["Container": "mp4,m4v,mov", "Type": "Video",
             "VideoCodec": "hevc,h264,dvh1,dvhe", "AudioCodec": "aac,eac3,ac3,alac,flac"],
            ["Container": "mp3,aac,m4a,flac,alac", "Type": "Audio"]
        ],
        "TranscodingProfiles": [
            ["Container": "mp4", "Type": "Video", "VideoCodec": "hevc,h264",
             "AudioCodec": "eac3,ac3,aac", "Protocol": "hls", "Context": "Streaming",
             "SegmentContainer": "mp4", "MinSegments": 1, "BreakOnNonKeyFrames": true]
        ],
        "CodecProfiles": [
            ["Type": "Video", "Codec": "hevc", "Conditions": [
                ["Condition": "LessThanEqual", "Property": "VideoBitDepth",
                 "Value": "10", "IsRequired": false],
                // The COMPLETE range list. Verified against the real
                // server: "DOVIWithHDR10Plus" missing from this list = the
                // whole file gets tone-mapped to 8-bit SDR.
                ["Condition": "EqualsAny", "Property": "VideoRangeType",
                 "Value": "SDR|HDR10|HDR10Plus|HLG|DOVI|DOVIWithHDR10|DOVIWithHDR10Plus|DOVIWithHLG|DOVIWithSDR|DOVIWithEL",
                 "IsRequired": false]
            ]],
            ["Type": "Video", "Codec": "h264", "Conditions": [
                ["Condition": "LessThanEqual", "Property": "VideoBitDepth",
                 "Value": "8", "IsRequired": false]
            ]]
        ],
        "SubtitleProfiles": [
            ["Format": "vtt", "Method": "Hls"]
        ]
    ]

    private func negotiatedPlaybackURL(itemId: String) async -> URL? {
        guard let token = accessToken, let userId, let base = streamBaseURL,
              var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }

        let isLocal = lanIsReachable
        let cap = isLocal ? 200_000_000 : RemoteStreamQuality.current.maxBitrate
        comps.path = "/Items/\(itemId)/PlaybackInfo"
        comps.queryItems = [
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "StartTimeTicks", value: "0"),
            URLQueryItem(name: "IsPlayback", value: "true"),
            URLQueryItem(name: "AutoOpenLiveStream", value: "true"),
            URLQueryItem(name: "MaxStreamingBitrate", value: "\(cap)"),
            URLQueryItem(name: "api_key", value: token)
        ]
        guard let url = comps.url else { return nil }

        var profile = Self.deviceProfile
        if !isLocal {
            profile["MaxStreamingBitrate"] = cap
            profile["MaxStaticBitrate"] = cap
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["DeviceProfile": profile])

        struct Info: Codable {
            struct Source: Codable {
                let Id: String?
                let Container: String?
                let SupportsDirectPlay: Bool?
                let SupportsDirectStream: Bool?
                let TranscodingUrl: String?
            }
            let MediaSources: [Source]?
        }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let info = try? JSONDecoder().decode(Info.self, from: data),
              let source = info.MediaSources?.first else {
            Log.error(.jellyfin, "PlaybackInfo failed — legacy URL path")
            return nil
        }

        // Native container the box can read: hand AVPlayer the raw file.
        if source.SupportsDirectPlay == true,
           let container = source.Container?.lowercased(),
           ["mp4", "m4v", "mov"].contains(container) {
            comps.path = "/Videos/\(itemId)/stream"
            comps.queryItems = [
                URLQueryItem(name: "static", value: "true"),
                URLQueryItem(name: "MediaSourceId", value: source.Id ?? itemId),
                URLQueryItem(name: "api_key", value: token)
            ]
            Log.info(.jellyfin, "negotiated: direct play (raw file, \(container))")
            return comps.url
        }

        // Server-built HLS honoring the profile: stream copy when the
        // profile allows the range/codec, re-encode only when truly needed.
        if var transcoding = source.TranscodingUrl {
            // The account's default-subtitle preference rides along as
            // SubtitleStreamIndex — and a selected PGS track forces burn-in,
            // which forces a full video re-encode. This app doesn't render
            // Jellyfin subtitle tracks, so drop the selection. (Verified on
            // the real server: with it, hevc_nvenc tonemap; without, copy.)
            transcoding = transcoding.replacingOccurrences(
                of: #"&SubtitleStreamIndex=\d+"#, with: "", options: .regularExpression)
            transcoding = transcoding.replacingOccurrences(
                of: #"&SubtitleMethod=\w+"#, with: "", options: .regularExpression)
            // Make copy intent explicit — belt and suspenders over the
            // profile conditions.
            transcoding += "&AllowVideoStreamCopy=true&AllowAudioStreamCopy=true"
            if let negotiated = URL(string: transcoding, relativeTo: base)?.absoluteURL {
                Log.info(.jellyfin, "negotiated: profile-matched HLS via PlaybackInfo (subs dropped, copy allowed)")
                return negotiated
            }
        }
        return nil
    }

    /// Asks the server how it is actually delivering the item: nil result =
    /// session not found yet; (true) = video bitstream passed through
    /// untouched (direct/remux); (false) = server-side re-encode.
    func fetchVideoDirect(itemId: String) async -> Bool? {
        guard let token = accessToken, let base = streamBaseURL,
              var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = "/Sessions"
        comps.queryItems = [URLQueryItem(name: "api_key", value: token)]
        guard let url = comps.url else { return nil }
        struct Session: Codable {
            struct Item: Codable { let Id: String? }
            struct Transcoding: Codable { let IsVideoDirect: Bool? }
            let NowPlayingItem: Item?
            let TranscodingInfo: Transcoding?
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let sessions = try? JSONDecoder().decode([Session].self, from: data),
              let mine = sessions.first(where: { $0.NowPlayingItem?.Id == itemId }) else { return nil }
        // No TranscodingInfo at all = direct play; otherwise trust its flag.
        return mine.TranscodingInfo?.IsVideoDirect ?? true
    }

    /// Jellyfin's playback-tracking endpoints require a stable PlaySessionId,
    /// the MediaSourceId being played, and a PlayMethod ("Transcode" for our
    /// HLS path). Without these the server logs the activity but does NOT
    /// persist UserData.PlaybackPositionTicks on the item, which breaks
    /// resume + Continue Watching + NextUp.
    ///
    /// The caller (PlayerViewController) generates a UUID per playback and
    /// passes it through all three Start/Progress/Stopped calls.
    func reportPlaybackStart(
        itemId: String,
        positionTicks: Int64 = 0,
        playSessionId: String,
        mediaSourceId: String? = nil
    ) async {
        let body: [String: Any] = [
            "ItemId":        itemId,
            "MediaSourceId": mediaSourceId ?? itemId,
            "PositionTicks": positionTicks,
            "PlaySessionId": playSessionId,
            "PlayMethod":    "Transcode",
            "CanSeek":       true
        ]
        await postWithRetry(path: "Sessions/Playing", body: body, label: "reportPlaybackStart")
    }

    func reportPlaybackProgress(
        itemId: String,
        positionTicks: Int64,
        isPaused: Bool,
        playSessionId: String,
        mediaSourceId: String? = nil
    ) async {
        let body: [String: Any] = [
            "ItemId":        itemId,
            "MediaSourceId": mediaSourceId ?? itemId,
            "PositionTicks": positionTicks,
            "IsPaused":      isPaused,
            "PlaySessionId": playSessionId,
            "PlayMethod":    "Transcode",
            "CanSeek":       true,
            "EventName":     "timeupdate"
        ]
        // Progress fires every 10s; a single failure is fine to drop (the next
        // tick supersedes it), so no retry — but log on 401 so expiry is visible.
        do { try await post(path: "Sessions/Playing/Progress", body: body) }
        catch { Log.error(.jellyfin, "reportPlaybackProgress failed: \(error)") }
    }

    /// Stopped is the most important report (it persists the final resume
    /// position). Retry with backoff so a transient blip doesn't lose progress.
    func reportPlaybackStopped(
        itemId: String,
        positionTicks: Int64,
        playSessionId: String,
        mediaSourceId: String? = nil
    ) async {
        let body: [String: Any] = [
            "ItemId":        itemId,
            "MediaSourceId": mediaSourceId ?? itemId,
            "PositionTicks": positionTicks,
            "PlaySessionId": playSessionId
        ]
        await postWithRetry(path: "Sessions/Playing/Stopped", body: body, label: "reportPlaybackStopped")
    }

    /// POSTs with up to 3 attempts and exponential backoff (0.5s, 1.5s). On a
    /// 401 it refreshes the session token via auto-login once, then retries —
    /// so an expired token mid-playback no longer silently loses resume state.
    private func postWithRetry(path: String, body: [String: Any], label: String) async {
        let delays: [UInt64] = [500_000_000, 1_500_000_000]
        var didReauth = false

        for attempt in 0...delays.count {
            do {
                try await post(path: path, body: body)
                return
            } catch JellyfinError.unauthorized where !didReauth {
                didReauth = true
                Log.error(.jellyfin, "\(label): 401 — re-authenticating")
                await autoLoginPreservingNothing()
                // retry immediately after re-auth (no backoff sleep)
            } catch {
                if attempt < delays.count {
                    Log.error(.jellyfin, "\(label) attempt \(attempt + 1) failed: \(error) — retrying")
                    try? await Task.sleep(nanoseconds: delays[attempt])
                } else {
                    Log.error(.jellyfin, "\(label) failed after retries: \(error)")
                }
            }
        }
    }

    /// Re-runs auto-login to refresh an expired token. Separate name so the
    /// retry path reads clearly at the call site.
    private func autoLoginPreservingNothing() async {
        await autoLogin()
    }

    // MARK: - Favorites

    /// Adds or removes an item from the user's favorites — backs "My List".
    func setFavorite(itemId: String, favorite: Bool) async throws {
        guard let userId else { throw JellyfinError.notConfigured }
        try await send(method: favorite ? "POST" : "DELETE",
                       path: "Users/\(userId)/FavoriteItems/\(itemId)")
    }

    /// Bodyless request for verb-style endpoints (favorite/unfavorite).
    private func send(method: String, path: String) async throws {
        guard let url = buildURL(path: path) else { throw JellyfinError.notConfigured }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authHeader, forHTTPHeaderField: "X-Emby-Authorization")
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.networkError }
        if http.statusCode == 401 { throw JellyfinError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            throw JellyfinError.serverError(http.statusCode)
        }
    }

    // MARK: - Images

    func imageURL(itemId: String, imageType: String, maxWidth: Int = 600) -> URL? {
        guard let base = buildURL(path: "Items/\(itemId)/Images/\(imageType)") else { return nil }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
            URLQueryItem(name: "quality", value: "90")
        ]
        return components?.url
    }

    // MARK: - Networking

    private func get(path: String, queryItems: [String: String]? = nil) async throws -> Data {
        guard let base = buildURL(path: path) else { throw JellyfinError.notConfigured }

        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw JellyfinError.notConfigured
        }
        if let queryItems {
            components.queryItems = queryItems.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else { throw JellyfinError.notConfigured }

        var request = URLRequest(url: url)
        request.setValue(authHeader, forHTTPHeaderField: "X-Emby-Authorization")

        Log.debug(.jellyfin, "GET \(Log.url(url))")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.networkError }

        Log.debug(.jellyfin, "-> \(http.statusCode) (\(data.count) bytes)")

        if http.statusCode == 401 { throw JellyfinError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            throw JellyfinError.serverError(http.statusCode)
        }

        return data
    }

    /// Played-state toggles. POST marks watched, DELETE clears watched AND
    /// the resume position; on a series/season id the server cascades to
    /// every episode.
    func setPlayed(itemId: String, played: Bool) async {
        guard let userId, let url = buildURL(path: "Users/\(userId)/PlayedItems/\(itemId)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = played ? "POST" : "DELETE"
        request.setValue(authHeader, forHTTPHeaderField: "X-Emby-Authorization")
        do {
            let (_, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200...299).contains(code) else {
                Log.error(.jellyfin, "setPlayed(\(played)) HTTP \(code)")
                return
            }
        } catch {
            Log.error(.jellyfin, "setPlayed failed: \(error)")
        }
    }

    private func post(path: String, body: [String: Any]) async throws {
        guard let url = buildURL(path: path) else { throw JellyfinError.notConfigured }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authHeader, forHTTPHeaderField: "X-Emby-Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.networkError }

        // Distinguish 401 so callers can trigger re-auth (matches get()).
        if http.statusCode == 401 { throw JellyfinError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            throw JellyfinError.serverError(http.statusCode)
        }
    }
}
