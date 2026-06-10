import Foundation

/// Channel record from get_live_streams. Decoding is deliberately lenient —
/// providers send archive flags as Int, String, or omit them entirely, and a
/// single strict field used to break decoding of the whole channel list.
struct XtreamStream: Codable, Identifiable {
    let name: String
    let streamId: Int
    let streamIcon: String?
    let categoryId: String?
    /// XMLTV channel id — joins this channel to guide data from xmltv.php.
    let epgChannelId: String?
    /// Catch-up: 1 when the provider archives this channel for timeshift.
    let tvArchive: Int?
    /// How many days back the archive reaches.
    let tvArchiveDuration: Int?

    var id: Int { streamId }

    var hasArchive: Bool { (tvArchive ?? 0) > 0 }
    var archiveDays: Int { tvArchiveDuration ?? 0 }

    enum CodingKeys: String, CodingKey {
        case name
        case streamId = "stream_id"
        case streamIcon = "stream_icon"
        case categoryId = "category_id"
        case epgChannelId = "epg_channel_id"
        case tvArchive = "tv_archive"
        case tvArchiveDuration = "tv_archive_duration"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        streamId = Self.lenientInt(c, .streamId) ?? -1
        streamIcon = try? c.decode(String.self, forKey: .streamIcon)
        categoryId = try? c.decode(String.self, forKey: .categoryId)
        epgChannelId = try? c.decode(String.self, forKey: .epgChannelId)
        tvArchive = Self.lenientInt(c, .tvArchive)
        tvArchiveDuration = Self.lenientInt(c, .tvArchiveDuration)
    }

    init(name: String, streamId: Int, streamIcon: String?, categoryId: String?,
         epgChannelId: String? = nil, tvArchive: Int? = nil, tvArchiveDuration: Int? = nil) {
        self.name = name
        self.streamId = streamId
        self.streamIcon = streamIcon
        self.categoryId = categoryId
        self.epgChannelId = epgChannelId
        self.tvArchive = tvArchive
        self.tvArchiveDuration = tvArchiveDuration
    }

    private static func lenientInt(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        if let i = try? c.decode(Int.self, forKey: key) { return i }
        if let s = try? c.decode(String.self, forKey: key) { return Int(s) }
        return nil
    }
}
