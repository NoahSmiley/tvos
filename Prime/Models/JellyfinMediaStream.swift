import Foundation

/// One ffprobe-analyzed stream inside a media file. Jellyfin runs ffprobe
/// against every file on import — these are measured numbers from the actual
/// bitstream, which is why the quality badges derive from Width/Height math
/// here rather than string-matching display titles.
struct JellyfinMediaStream: Codable, Equatable {
    let type: String?
    let displayTitle: String?
    let codec: String?
    let profile: String?
    let width: Int?
    let height: Int?
    let bitRate: Int?
    let bitDepth: Int?
    let videoRangeType: String?
    let averageFrameRate: Double?
    let channels: Int?
    let channelLayout: String?
    let sampleRate: Int?
    let language: String?
    let isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case displayTitle = "DisplayTitle"
        case codec = "Codec"
        case profile = "Profile"
        case width = "Width"
        case height = "Height"
        case bitRate = "BitRate"
        case bitDepth = "BitDepth"
        case videoRangeType = "VideoRangeType"
        case averageFrameRate = "AverageFrameRate"
        case channels = "Channels"
        case channelLayout = "ChannelLayout"
        case sampleRate = "SampleRate"
        case language = "Language"
        case isDefault = "IsDefault"
    }

    // MARK: Video

    /// Resolution class computed from measured pixels — width-first so
    /// scope-ratio files (3840×1600) still classify as 4K.
    var resolutionClass: String? {
        guard let width, let height, width > 0 else { return nil }
        if width >= 3200 || height >= 1800 { return "4K" }
        if width >= 2400 || height >= 1320 { return "1440p" }
        if width >= 1860 || height >= 1000 { return "1080p" }
        if width >= 1260 || height >= 690 { return "720p" }
        return "SD"
    }

    /// "HEVC", "H.264", "AV1" from the ffprobe codec id.
    var codecLabel: String? {
        guard let codec = codec?.lowercased() else { return nil }
        switch codec {
        case "hevc", "h265": return "HEVC"
        case "h264", "avc": return "H.264"
        case "av1": return "AV1"
        case "mpeg2video": return "MPEG-2"
        case "vp9": return "VP9"
        default: return codec.uppercased()
        }
    }

    /// "Dolby Vision" / "HDR10+" / "HDR10" / "HLG" / "SDR" from Jellyfin's
    /// VideoRangeType (itself read from the bitstream's transfer metadata).
    var dynamicRangeLabel: String? {
        guard let range = videoRangeType?.uppercased() else { return nil }
        if range.contains("DOVI") { return "Dolby Vision" }
        if range.contains("HDR10PLUS") || range.contains("HDR10+") { return "HDR10+" }
        if range.contains("HDR10") { return "HDR10" }
        if range.contains("HLG") { return "HLG" }
        if range.contains("SDR") { return "SDR" }
        return range
    }

    /// Full video spec for detail pages:
    /// "4K 3840×2160 · HEVC 10-bit · Dolby Vision · 24.7 Mb/s".
    var videoSpecLine: String? {
        guard type == "Video" else { return nil }
        var parts: [String] = []
        if let cls = resolutionClass, let width, let height {
            parts.append("\(cls) \(width)×\(height)")
        }
        if var codec = codecLabel {
            if let bitDepth, bitDepth > 8 { codec += " \(bitDepth)-bit" }
            parts.append(codec)
        }
        if let range = dynamicRangeLabel, range != "SDR" { parts.append(range) }
        if let fps = averageFrameRate, fps > 0 { parts.append(String(format: "%.5g fps", fps)) }
        if let bitRate, bitRate > 0 { parts.append(String(format: "%.1f Mb/s", Double(bitRate) / 1_000_000)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Audio

    /// "Dolby TrueHD Atmos 7.1" / "Dolby Digital+ 5.1" / "AAC 2.0".
    var audioSpecLine: String? {
        guard type == "Audio" else { return nil }
        var name: String
        switch (codec ?? "").lowercased() {
        case "eac3": name = "Dolby Digital+"
        case "ac3": name = "Dolby Digital"
        case "truehd": name = "Dolby TrueHD"
        case "dts": name = "DTS"
        case "aac": name = "AAC"
        case "flac": name = "FLAC"
        case "opus": name = "Opus"
        case "mp3": name = "MP3"
        case "pcm_s16le", "pcm_s24le": name = "PCM"
        case "": return displayTitle
        default: name = (codec ?? "").uppercased()
        }
        if profile?.localizedCaseInsensitiveContains("atmos") == true { name += " Atmos" }
        if let channels {
            switch channels {
            case 1: name += " Mono"
            case 2: name += " 2.0"
            case 6: name += " 5.1"
            case 8: name += " 7.1"
            default: name += " \(channels)ch"
            }
        }
        return name
    }
}
