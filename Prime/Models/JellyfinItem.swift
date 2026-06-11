import Foundation

struct JellyfinItem: Codable, Hashable {
    let id: String
    let name: String
    let type: String
    let seriesName: String?
    let overview: String?
    let productionYear: Int?
    let communityRating: Double?
    let officialRating: String?
    let runTimeTicks: Int64?
    let userData: JellyfinUserData?
    let imageTags: [String: String]?
    let backdropImageTags: [String]?
    let genres: [String]?
    let people: [JellyfinPerson]?
    let mediaStreams: [JellyfinMediaStream]?
    let chapters: [JellyfinChapter]?
    let seasonId: String?
    let seriesId: String?
    let indexNumber: Int?
    let parentIndexNumber: Int?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case seriesName = "SeriesName"
        case overview = "Overview"
        case productionYear = "ProductionYear"
        case communityRating = "CommunityRating"
        case officialRating = "OfficialRating"
        case runTimeTicks = "RunTimeTicks"
        case userData = "UserData"
        case imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags"
        case genres = "Genres"
        case people = "People"
        case mediaStreams = "MediaStreams"
        case chapters = "Chapters"
        case seasonId = "SeasonId"
        case seriesId = "SeriesId"
        case indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber"
    }

    var runtimeMinutes: Int? {
        guard let ticks = runTimeTicks else { return nil }
        return Int(ticks / 600_000_000)
    }

    /// Resolution badge ("4K" / "1080p") computed from the video stream's
    /// measured pixel dimensions — ffprobe's analysis of the actual file, not
    /// a string match on the title. Title heuristic only as a last resort for
    /// items the server hasn't probed.
    var qualityBadge: String? {
        guard let video = mediaStreams?.first(where: { $0.type == "Video" }) else { return nil }
        if let cls = video.resolutionClass { return cls }
        guard let title = video.displayTitle?.uppercased() else { return nil }
        if title.contains("4K") || title.contains("2160") || title.contains("UHD") { return "4K" }
        if title.contains("1080") || title.contains("720") || title.contains("HD") { return "HD" }
        return nil
    }

    /// "DOLBY VISION" / "HDR10" chip for detail pages; nil for SDR (only
    /// above-baseline formats earn a badge).
    var dynamicRangeBadge: String? {
        guard let range = mediaStreams?
            .first(where: { $0.type == "Video" })?.dynamicRangeLabel,
            range != "SDR" else { return nil }
        return range
    }

    /// Quiet one-line tech read-out for the detail page: video + audio specs
    /// from the server's ffprobe analysis.
    var techSpecLine: String? {
        guard let streams = mediaStreams else { return nil }
        let video = streams.first(where: { $0.type == "Video" })?.videoSpecLine
        let audio = (streams.first(where: { $0.type == "Audio" && ($0.isDefault ?? false) })
                     ?? streams.first(where: { $0.type == "Audio" }))?.audioSpecLine
        let parts = [video, audio].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "   ·   ")
    }

    /// Minutes remaining for a partially-watched item, for "23 min left"
    /// labels on Continue Watching cards. nil if not started or no runtime.
    var minutesRemaining: Int? {
        guard let total = runTimeTicks, total > 0,
              let played = userData?.playbackPositionTicks, played > 0 else { return nil }
        let remaining = total - played
        guard remaining > 0 else { return nil }
        return max(1, Int(remaining / 600_000_000))
    }

    var primaryImageURL: URL? {
        guard let tags = imageTags, tags["Primary"] != nil else { return nil }
        return JellyfinAPI.shared.imageURL(itemId: id, imageType: "Primary")
    }

    /// For episodes, returns the series poster instead of the episode thumbnail
    var seriesPrimaryImageURL: URL? {
        guard let seriesId else { return nil }
        return JellyfinAPI.shared.imageURL(itemId: seriesId, imageType: "Primary")
    }

    /// Best poster image: series poster for episodes, own primary for everything else
    var bestPosterURL: URL? {
        if type == "Episode", let seriesURL = seriesPrimaryImageURL {
            return seriesURL
        }
        return primaryImageURL
    }

    var backdropImageURL: URL? {
        guard let tags = backdropImageTags, !tags.isEmpty else { return nil }
        // Continue Watching thumbs render at 480pt = 960px on the 2x panel;
        // the 600px default upscaled visibly soft.
        return JellyfinAPI.shared.imageURL(itemId: id, imageType: "Backdrop", maxWidth: 960)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: JellyfinItem, rhs: JellyfinItem) -> Bool {
        lhs.id == rhs.id
    }
}
