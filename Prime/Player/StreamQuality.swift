import UIKit
import AVKit
import CoreMedia

// MARK: - Measured quality

/// What the decoder is *actually* rendering — read from the AVPlayerItem's
/// presentation size, track format descriptions, and access log. This is the
/// ground truth the Quality panel shows: measured, never inferred from names
/// or metadata.
struct MeasuredQuality: Equatable {
    var width = 0
    var height = 0
    var fps: Double = 0
    var videoCodec: String?
    var dynamicRange: String?
    var bitDepth: Int?
    /// Bitrate the stream declares for itself (playlist BANDWIDTH).
    var indicatedMbps: Double = 0
    /// Bytes-over-wire ÷ content seconds downloaded — the true delivered rate.
    var deliveredMbps: Double = 0
    var audioCodec: String?
    var audioChannels = 0
    var sampleRate = 0
    var droppedFrames = 0

    var hasVideo: Bool { width > 0 && height > 0 }

    /// Resolution class from measured pixels. Width-first so scope-ratio
    /// content (3840×1600) still reads as 4K.
    var resolutionClass: String? {
        guard hasVideo else { return nil }
        if width >= 3200 || height >= 1800 { return "4K" }
        if width >= 2400 || height >= 1320 { return "1440p" }
        if width >= 1860 || height >= 1000 { return "1080p" }
        if width >= 1260 || height >= 690 { return "720p" }
        return "SD"
    }

    /// Rank on ChannelFeeds' claimed-rank scale (lower is better), so a
    /// live measurement can be compared against name-tag claims directly.
    var feedRank: Double {
        if width >= 3200 || height >= 1800 { return 0 }
        if width >= 2400 || height >= 1320 { return 0.5 }
        if width >= 1860 || height >= 1000 { return 1 }
        if width >= 1260 || height >= 690 { return 2 }
        return 4
    }

    var channelLabel: String? {
        switch audioChannels {
        case 0: return nil
        case 1: return "Mono"
        case 2: return "2.0 Stereo"
        case 6: return "5.1 Surround"
        case 8: return "7.1 Surround"
        default: return "\(audioChannels) ch"
        }
    }
}

// MARK: - Claimed quality

/// What the source *says* it is — Jellyfin's ffprobe file analysis for VOD,
/// or the channel's name tag for live TV. The panel reconciles this against
/// the measurement and renders a verdict.
struct ClaimedQuality {
    /// Where the claim comes from, e.g. "Source file analysis" / "Channel label".
    var sourceLabel: String
    var width: Int?
    var height: Int?
    var resolutionClass: String?
    var videoCodec: String?
    var dynamicRange: String?
    var mbps: Double?
    var audioDescription: String?

    var summary: String {
        var parts: [String] = []
        if let width, let height, width > 0 { parts.append("\(width) × \(height)") }
        else if let resolutionClass { parts.append(resolutionClass) }
        if let videoCodec { parts.append(videoCodec) }
        if let dynamicRange, dynamicRange != "SDR" { parts.append(dynamicRange) }
        if let mbps, mbps > 0 { parts.append(String(format: "%.1f Mb/s", mbps)) }
        if let audioDescription { parts.append(audioDescription) }
        return parts.isEmpty ? "No data" : parts.joined(separator: " · ")
    }

    /// File-analysis claim from Jellyfin's ffprobe data.
    static func from(item: JellyfinItem) -> ClaimedQuality? {
        guard let streams = item.mediaStreams else { return nil }
        let video = streams.first(where: { $0.type == "Video" })
        let audio = streams.first(where: { $0.type == "Audio" && ($0.isDefault ?? false) })
                 ?? streams.first(where: { $0.type == "Audio" })
        guard video != nil || audio != nil else { return nil }
        return ClaimedQuality(
            sourceLabel: "Source file analysis",
            width: video?.width,
            height: video?.height,
            resolutionClass: video?.resolutionClass,
            videoCodec: video?.codecLabel,
            dynamicRange: video?.dynamicRangeLabel,
            mbps: video?.bitRate.map { Double($0) / 1_000_000 },
            audioDescription: audio?.audioSpecLine)
    }

    /// Name-tag claim for a live channel ("US| ESPN FHD" claims 1080p).
    static func from(liveStreamName name: String) -> ClaimedQuality {
        let (tag, _) = ChannelFeeds.qualityTag(for: name)
        return ClaimedQuality(
            sourceLabel: "Channel label",
            width: nil, height: nil,
            resolutionClass: tag,
            videoCodec: nil, dynamicRange: nil, mbps: nil,
            audioDescription: nil)
    }
}

// MARK: - Verification ledger

/// A decoder-confirmed measurement of one provider feed, persisted across
/// launches. THE rule of the quality system: a feed's rank and label come
/// from here once it has ever been measured — provider claims only matter
/// for feeds we haven't seen yet.
struct VerifiedMeasurement: Codable {
    let width: Int
    let height: Int
    let fps: Double
    let videoCodec: String?
    let dynamicRange: String?
    let deliveredMbps: Double
    let at: Date

    var resolutionClass: String {
        if width >= 3200 || height >= 1800 { return "4K" }
        if width >= 2400 || height >= 1320 { return "1440p" }
        if width >= 1860 || height >= 1000 { return "1080p" }
        if width >= 1260 || height >= 690 { return "720p" }
        return "SD"
    }

    /// Same scale as ChannelFeeds' claimed ranks (lower is better) so
    /// measured and claimed feeds sort on one axis.
    var rank: Double {
        if width >= 3200 || height >= 1800 { return 0 }
        if width >= 2400 || height >= 1320 { return 0.5 }
        if width >= 1860 || height >= 1000 { return 1 }
        if width >= 1260 || height >= 690 { return 2 }
        return 4
    }
}

enum VerifiedQualityStore {

    private static let defaultsKey = "live.verifiedQuality"
    private static let lock = NSLock()
    private static var cache: [String: VerifiedMeasurement]?

    private static func all() -> [String: VerifiedMeasurement] {
        if let cache { return cache }
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: VerifiedMeasurement].self, from: data) else {
            cache = [:]
            return [:]
        }
        cache = decoded
        return decoded
    }

    static func lookup(streamId: Int) -> VerifiedMeasurement? {
        lock.lock(); defer { lock.unlock() }
        return all()[String(streamId)]
    }

    /// Records the decoder's word. Every playback path feeds this — tunes,
    /// feed switches, and the billboard preview while browsing — so the
    /// ledger fills in during normal use.
    static func record(streamId: Int, _ m: MeasuredQuality) {
        guard m.hasVideo else { return }
        lock.lock(); defer { lock.unlock() }
        var map = all()
        let key = String(streamId)
        if let existing = map[key] {
            let fresh = Date().timeIntervalSince(existing.at) < 7 * 86_400
            // A proven measurement can only be RAISED while fresh: ABR
            // startup rungs, congestion dips, and the small billboard
            // preview layer must never demote a feed the decoder has
            // already maxed out. Downgrades only land once the proof ages.
            if fresh, m.width * m.height < existing.width * existing.height { return }
            // Same shape: rewrite only to backfill codec/fps or daily.
            if fresh, m.width == existing.width, m.height == existing.height,
               existing.videoCodec != nil || m.videoCodec == nil,
               existing.fps >= m.fps,
               Date().timeIntervalSince(existing.at) < 86_400 { return }
        }
        map[key] = VerifiedMeasurement(
            width: m.width, height: m.height, fps: m.fps,
            videoCodec: m.videoCodec, dynamicRange: m.dynamicRange,
            deliveredMbps: m.deliveredMbps, at: Date())
        cache = map
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

// MARK: - Live channel feeds

/// Quality variants of one live channel — most providers carry the same
/// channel as separate 4K/FHD/HD/SD streams. Grouped by ChannelNames.base.
struct ChannelFeed {
    let stream: XtreamStream
    /// What the provider's name claims ("4K", "FHD 1080p", …) — or the
    /// affiliate's market ("WABC New York") for broadcast networks.
    let label: String
    /// Claimed rank from the name tag (lower is better).
    let rank: Int
    /// Decoder-confirmed truth, when this feed has ever been measured.
    let verified: VerifiedMeasurement?
    /// Local-market affiliate of a broadcast network (ABC/NBC/CBS/FOX/CW).
    var isAffiliate: Bool = false

    /// Measured rank when verified — claims from measured feeds are
    /// ignored. Unmeasured feeds keep their claimed rank (they get probed
    /// once, measured, and fall into place).
    var effectiveRank: Double { verified?.rank ?? Double(rank) }

    /// The quality we're willing to put on screen: measured class when
    /// verified, otherwise explicitly "Reported".
    var displayLabel: String {
        if isAffiliate {
            if let verified { return "\(label) · \(verified.resolutionClass)" }
            return label
        }
        if let verified { return verified.resolutionClass }
        return "Reported \(label)"
    }

    var isVerified: Bool { verified != nil }

    /// True when the decoder caught the provider lying about this feed.
    var isMislabeled: Bool {
        guard let verified else { return false }
        return verified.rank > Double(rank) + 0.1
    }
}

enum ChannelFeeds {

    /// (label, sort rank) read from the raw provider name. Order of checks
    /// matters: "FHD" contains "HD".
    static func qualityTag(for name: String) -> (String, Int) {
        let u = name.uppercased()
        if u.contains("4K") || u.contains("UHD") || u.contains("2160") { return ("4K", 0) }
        if u.contains("FHD") || u.contains("1080") { return ("FHD 1080p", 1) }
        if u.contains("ᴴᴰ") || u.range(of: #"\bHD\b"#, options: .regularExpression) != nil
            || u.contains("720") { return ("HD 720p", 2) }
        if u.range(of: #"\bSD\b"#, options: .regularExpression) != nil
            || u.contains("480") || u.contains("576") { return ("SD", 4) }
        return ("Standard feed", 3)
    }

    /// Country namespaces whose feeds are interchangeable with the US
    /// lineup on this provider. Critical: the full catalog carries foreign
    /// editions under the same brand (NL| ESPN is Dutch ESPN, MK| HBO is
    /// Macedonian HBO — different channels, not quality variants). The 4K|
    /// tier is the provider's US-content UHD section.
    private static let allowedPrefixes: Set<String> = ["US", "USA", "4K", "GO", "CITY", ""]

    private static func countryPrefix(_ name: String) -> String {
        guard let i = name.firstIndex(of: "|") else { return "" }
        let p = name[name.startIndex..<i].trimmingCharacters(in: .whitespaces).uppercased()
        return p.count <= 5 ? p : "??"
    }

    /// Grouping key for a stream: affiliates resolve to their NETWORK so
    /// that being tuned to "ABC WCVB BOSTON" still groups with "ABC" and
    /// every other affiliate — otherwise the Feeds list collapses to one
    /// entry the moment you switch onto an affiliate.
    static func groupKey(for name: String) -> String {
        let base = ChannelNames.base(name).uppercased()
        if let net = networkBase(base) { return net }
        return base
    }

    private static func networkBase(_ base: String) -> String? {
        for net in broadcastNetworks {
            let n = net == "THE CW" ? "CW" : net
            if base == n { return n }
            guard base.hasPrefix(n + " ") || base.hasPrefix(n + "-") else { continue }
            let rest = String(base.dropFirst(n.count + 1)).trimmingCharacters(in: .whitespaces)
            if rest.range(of: #"^[WK][A-Z]{2,4}\b"#, options: .regularExpression) != nil
               || rest.range(of: #"^\d{1,2} .*\([WK][A-Z]{2,4}\)"#, options: .regularExpression) != nil {
                return n
            }
        }
        return nil
    }

    /// All feeds of the same channel in the provider catalog, best first.
    static func variants(of stream: XtreamStream, in catalog: [XtreamStream]) -> [ChannelFeed] {
        let base = groupKey(for: stream.name)
        guard !base.isEmpty else { return [] }
        let homePrefix = countryPrefix(stream.name)
        // "AMC PLUS" base-folds onto "AMC" but is a different channel —
        // only offer PLUS feeds when the tuned channel itself is a PLUS.
        let tunedIsPlus = stream.name.uppercased().range(of: #"\bPLUS\b"#, options: .regularExpression) != nil
        var feeds = catalog
            .filter { ChannelNames.base($0.name).uppercased() == base }
            .filter {
                let p = countryPrefix($0.name)
                return p == homePrefix || Self.allowedPrefixes.contains(p)
            }
            .filter { !ChannelLineup.isExcludedName($0.name) }
            .filter {
                tunedIsPlus ||
                $0.name.uppercased().range(of: #"\bPLUS\b"#, options: .regularExpression) == nil
            }
            .map { s -> ChannelFeed in
                let (label, rank) = qualityTag(for: s.name)
                return ChannelFeed(stream: s, label: label, rank: rank,
                                   verified: VerifiedQualityStore.lookup(streamId: s.streamId))
            }
        if !feeds.contains(where: { $0.stream.streamId == stream.streamId }) {
            let (label, rank) = qualityTag(for: stream.name)
            feeds.append(ChannelFeed(stream: stream, label: label, rank: rank,
                                     verified: VerifiedQualityStore.lookup(streamId: stream.streamId)))
        }
        // Broadcast networks: the local affiliates ARE the alternate feeds
        // ("ABC" alone often maps to a single — sometimes broken — provider
        // stream, while WABC/KGO/WLS all carry the network broadcast).
        if Self.broadcastNetworks.contains(base) {
            let net = base == "THE CW" ? "CW" : base
            for s in catalog {
                let b = ChannelNames.base(s.name).uppercased()
                guard b != base,
                      b.hasPrefix(net + " ") || b.hasPrefix(net + "-"),
                      !ChannelLineup.isExcludedName(s.name) else { continue }
                let p = countryPrefix(s.name)
                guard p == homePrefix || Self.allowedPrefixes.contains(p) else { continue }
                let rest = String(b.dropFirst(net.count + 1)).trimmingCharacters(in: .whitespaces)
                // Real affiliates carry a W/K callsign ("WABC NEW YORK",
                // "18 DOTHAN AL (WDHN)") — this is what keeps "ABC NEWS"
                // and "FOX SPORTS 1" out.
                guard rest.range(of: #"^[WK][A-Z]{2,4}\b"#, options: .regularExpression) != nil
                   || rest.range(of: #"^\d{1,2} .*\([WK][A-Z]{2,4}\)"#, options: .regularExpression) != nil
                else { continue }
                feeds.append(ChannelFeed(
                    stream: s, label: Self.affiliateLabel(rest), rank: 3,
                    verified: VerifiedQualityStore.lookup(streamId: s.streamId),
                    isAffiliate: true))
            }
        }

        var seen = Set<Int>()
        feeds = feeds.filter { seen.insert($0.stream.streamId).inserted }
        // Measured truth dominates: a feed verified at 1080p outranks one
        // verified at 720p regardless of names; an unmeasured "4K" claim
        // still sorts high so it gets probed (and demoted if it lied). On
        // equal rank, prefer the UNKNOWN feed — probing it either finds
        // something better or verifies it away; settling early on a known-
        // mediocre feed would leave quality on the table forever. Among
        // fully verified peers, higher frame rate then delivered bitrate.
        feeds.sort {
            if $0.effectiveRank != $1.effectiveRank { return $0.effectiveRank < $1.effectiveRank }
            if $0.isVerified != $1.isVerified { return !$0.isVerified }
            if let a = $0.verified, let b = $1.verified {
                if a.fps != b.fps { return a.fps > b.fps }
                if a.deliveredMbps != b.deliveredMbps { return a.deliveredMbps > b.deliveredMbps }
            }
            if $0.isAffiliate, $1.isAffiliate {
                let aNY = $0.label.uppercased().contains("NEW YORK")
                let bNY = $1.label.uppercased().contains("NEW YORK")
                if aNY != bNY { return aNY }
            }
            return $0.stream.name < $1.stream.name
        }
        return feeds
    }

    private static let broadcastNetworks: Set<String> = [
        "ABC", "NBC", "CBS", "FOX", "CW", "THE CW", "PBS", "MYNETWORKTV"
    ]

    /// "WABC NEW YORK" → "WABC New York" (callsign stays uppercase).
    private static func affiliateLabel(_ rest: String) -> String {
        let words = rest.split(separator: " ").map(String.init)
        guard let first = words.first else { return rest }
        let tail = words.dropFirst().map { w -> String in
            w.count <= 2 ? w : w.prefix(1).uppercased() + w.dropFirst().lowercased()
        }
        return ([first] + tail).joined(separator: " ")
    }
}

// MARK: - Feed preference

/// Per-channel feed choice, keyed by base name. Tuning resolves through
/// here: the user's saved pick when one exists, otherwise the best-ranked
/// feed the provider carries — so "ESPN" always opens the strongest ESPN.
enum ChannelFeedPreference {

    private static let defaultsKey = "live.feedPreference"

    private static func map() -> [String: Int] {
        (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Int]) ?? [:]
    }

    static func saved(forBase base: String) -> Int? {
        map()[ChannelFeeds.groupKey(for: base)]
    }

    static func set(streamId: Int, forBase base: String) {
        var m = map()
        m[ChannelFeeds.groupKey(for: base)] = streamId
        UserDefaults.standard.set(m, forKey: defaultsKey)
    }

    static func clear(forBase base: String) {
        var m = map()
        m.removeValue(forKey: ChannelFeeds.groupKey(for: base))
        UserDefaults.standard.set(m, forKey: defaultsKey)
    }

    /// The stream that should actually play when `stream` is tuned. Falls
    /// back to the stream itself when the catalog isn't in memory yet.
    static func resolve(_ stream: XtreamStream, catalog: [XtreamStream]) -> XtreamStream {
        let feeds = ChannelFeeds.variants(of: stream, in: catalog)
        guard let best = feeds.first else { return stream }
        if let savedId = saved(forBase: stream.name),
           let pick = feeds.first(where: { $0.stream.streamId == savedId }) {
            return pick.stream
        }
        return best.stream
    }
}

// MARK: - Monitor

/// Attaches to an AVPlayerItem and continuously measures what is actually
/// being decoded and delivered. Fires `onUpdate` on the main thread whenever
/// any measured value changes.
final class StreamQualityMonitor {

    private(set) var current = MeasuredQuality()
    var onUpdate: ((MeasuredQuality) -> Void)?

    private weak var item: AVPlayerItem?
    private var sizeObserver: NSKeyValueObservation?
    private var timer: Timer?

    func attach(to item: AVPlayerItem) {
        detach()
        self.item = item
        current = MeasuredQuality()

        sizeObserver = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            let size = item.presentationSize
            Task { @MainActor [weak self] in
                guard let self, size.width > 0 else { return }
                var q = self.current
                q.width = Int(size.width.rounded())
                q.height = Int(size.height.rounded())
                self.publish(q)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.sample()
        }
        timer?.tolerance = 0.5
        sample()
    }

    func detach() {
        sizeObserver?.invalidate()
        sizeObserver = nil
        timer?.invalidate()
        timer = nil
        item = nil
    }

    deinit {
        sizeObserver?.invalidate()
        timer?.invalidate()
    }

    private func publish(_ q: MeasuredQuality) {
        guard q != current else { return }
        current = q
        onUpdate?(q)
    }

    private func sample() {
        guard let item else { return }

        var q = current
        if let events = item.accessLog()?.events {
            // Sum the whole log: per-event averages bounce around; the
            // aggregate is the honest delivered rate.
            var bytes: Int64 = 0
            var seconds: Double = 0
            for e in events {
                if e.numberOfBytesTransferred > 0 { bytes += e.numberOfBytesTransferred }
                if e.segmentsDownloadedDuration > 0 { seconds += e.segmentsDownloadedDuration }
            }
            if seconds > 1 { q.deliveredMbps = Double(bytes) * 8 / seconds / 1_000_000 }
            if let last = events.last {
                if last.indicatedBitrate > 0 { q.indicatedMbps = last.indicatedBitrate / 1_000_000 }
                if last.numberOfDroppedVideoFrames >= 0 {
                    q.droppedFrames = Int(last.numberOfDroppedVideoFrames)
                }
            }
        }
        publish(q)

        for track in item.tracks {
            guard let assetTrack = track.assetTrack else { continue }
            let mediaType = assetTrack.mediaType
            Task { [weak self] in
                guard let self,
                      let descs = try? await assetTrack.load(.formatDescriptions),
                      let desc = descs.first else { return }
                let fps = (try? await assetTrack.load(.nominalFrameRate)) ?? 0
                await MainActor.run {
                    guard self.item != nil else { return }
                    var q = self.current
                    if mediaType == .video {
                        Self.absorbVideo(desc, fps: Double(fps), into: &q)
                    } else if mediaType == .audio {
                        Self.absorbAudio(desc, into: &q)
                    }
                    self.publish(q)
                }
            }
        }
    }

    // MARK: Format-description decoding

    private static func absorbVideo(_ desc: CMFormatDescription, fps: Double, into q: inout MeasuredQuality) {
        q.videoCodec = videoCodecName(CMFormatDescriptionGetMediaSubType(desc))
        if fps > 0 { q.fps = fps }

        let isDolbyVision = q.videoCodec?.contains("Dolby Vision") == true
        if let transfer = CMFormatDescriptionGetExtension(
            desc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String {
            if isDolbyVision {
                q.dynamicRange = "Dolby Vision"
            } else if transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) {
                q.dynamicRange = "HDR10"
            } else if transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) {
                q.dynamicRange = "HLG"
            } else {
                q.dynamicRange = "SDR"
            }
        } else if isDolbyVision {
            q.dynamicRange = "Dolby Vision"
        }

        if let bits = CMFormatDescriptionGetExtension(
            desc, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int {
            q.bitDepth = bits
        }
    }

    private static func absorbAudio(_ desc: CMFormatDescription, into q: inout MeasuredQuality) {
        q.audioCodec = audioCodecName(CMFormatDescriptionGetMediaSubType(desc))
        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
            if asbd.mSampleRate > 0 { q.sampleRate = Int(asbd.mSampleRate) }
            if asbd.mChannelsPerFrame > 0 { q.audioChannels = Int(asbd.mChannelsPerFrame) }
        }
        if let layout = CMAudioFormatDescriptionGetChannelLayout(desc, sizeOut: nil)?.pointee {
            let n = Int(AudioChannelLayoutTag_GetNumberOfChannels(layout.mChannelLayoutTag))
            if n > q.audioChannels { q.audioChannels = n }
        }
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [
            UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    private static func videoCodecName(_ sub: FourCharCode) -> String {
        switch fourCC(sub) {
        case "hvc1", "hev1": return "HEVC"
        case "avc1", "avc3": return "H.264"
        case "dvh1", "dvhe": return "Dolby Vision (HEVC)"
        case "av01": return "AV1"
        case "mp4v": return "MPEG-4"
        case "mp2v": return "MPEG-2"
        default: return fourCC(sub).trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    private static func audioCodecName(_ sub: FourCharCode) -> String {
        switch fourCC(sub) {
        case "aac ", "aach", "aacl": return "AAC"
        case "ec-3", "ec+3": return "Dolby Digital+"
        case "ac-3": return "Dolby Digital"
        case "alac": return "Apple Lossless"
        case "lpcm": return "PCM (uncompressed)"
        case "flac": return "FLAC"
        case ".mp3", "mp3 ": return "MP3"
        case "opus": return "Opus"
        default: return fourCC(sub).trimmingCharacters(in: .whitespaces).uppercased()
        }
    }
}

// MARK: - Quality info panel

/// "Quality" tab in the player's swipe-down info panel. Three columns —
/// VIDEO / AUDIO / DELIVERY — all from live decoder measurements, with the
/// source claim and a reconciliation verdict underneath.
final class QualityInfoViewController: UIViewController {

    private var claimed: ClaimedQuality?
    private var measured = MeasuredQuality()

    private let resolutionValue = QualityRow("Resolution")
    private let frameRateValue = QualityRow("Frame rate")
    private let codecValue = QualityRow("Codec")
    private let rangeValue = QualityRow("Dynamic range")
    private let audioFormatValue = QualityRow("Format")
    private let audioChannelsValue = QualityRow("Channels")
    private let sampleRateValue = QualityRow("Sample rate")
    private let declaredValue = QualityRow("Stream declares")
    private let deliveredValue = QualityRow("Delivered (measured)")
    private let droppedValue = QualityRow("Dropped frames")
    private let serverPathValue = QualityRow("Server path")
    /// Server-confirmed delivery path (Jellyfin Sessions API): true = the
    /// source video bitstream is passed through untouched.
    private var serverVideoDirect: Bool?
    private let claimLabel = UILabel()
    private let verdictDot = UIView()
    private let verdictLabel = UILabel()

    init(claimed: ClaimedQuality?) {
        self.claimed = claimed
        super.init(nibName: nil, bundle: nil)
        title = "Quality"
        preferredContentSize = CGSize(width: 0, height: 420)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()

        let columns = UIStackView(arrangedSubviews: [
            makeColumn("Video", rows: [resolutionValue, frameRateValue, codecValue, rangeValue]),
            makeColumn("Audio", rows: [audioFormatValue, audioChannelsValue, sampleRateValue]),
            makeColumn("Delivery", rows: [declaredValue, deliveredValue, droppedValue, serverPathValue])
        ])
        columns.axis = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 48
        columns.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(columns)

        claimLabel.font = AppTheme.font(20)
        claimLabel.textColor = UIColor(white: 0.55, alpha: 1)
        claimLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(claimLabel)

        verdictDot.layer.cornerRadius = 7
        verdictDot.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(verdictDot)

        verdictLabel.font = AppTheme.font(24, weight: .semibold)
        verdictLabel.textColor = .white
        verdictLabel.numberOfLines = 2
        verdictLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(verdictLabel)

        NSLayoutConstraint.activate([
            columns.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            columns.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 80),
            columns.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),

            claimLabel.topAnchor.constraint(equalTo: columns.bottomAnchor, constant: 28),
            claimLabel.leadingAnchor.constraint(equalTo: columns.leadingAnchor),

            verdictDot.centerYAnchor.constraint(equalTo: verdictLabel.centerYAnchor),
            verdictDot.leadingAnchor.constraint(equalTo: columns.leadingAnchor),
            verdictDot.widthAnchor.constraint(equalToConstant: 14),
            verdictDot.heightAnchor.constraint(equalToConstant: 14),

            verdictLabel.topAnchor.constraint(equalTo: claimLabel.bottomAnchor, constant: 12),
            verdictLabel.leadingAnchor.constraint(equalTo: verdictDot.trailingAnchor, constant: 14),
            verdictLabel.trailingAnchor.constraint(equalTo: columns.trailingAnchor)
        ])

        render()
    }

    func update(claimed: ClaimedQuality?) {
        self.claimed = claimed
        if isViewLoaded { render() }
    }

    func apply(_ measured: MeasuredQuality) {
        self.measured = measured
        if isViewLoaded { render() }
    }

    /// Server's own answer for how it is delivering the video (Jellyfin
    /// Sessions API) — cross-checks the client-side measurement.
    func setServerVideoDirect(_ direct: Bool?) {
        serverVideoDirect = direct
        if isViewLoaded { render() }
    }

    private func render() {
        let q = measured
        if q.hasVideo {
            var res = "\(q.width) × \(q.height)"
            if let cls = q.resolutionClass { res += "  (\(cls))" }
            resolutionValue.set(res)
        } else {
            resolutionValue.set("Measuring…")
        }
        frameRateValue.set(q.fps > 0 ? String(format: "%.5g fps", q.fps) : "—")
        var codec = q.videoCodec ?? "—"
        if let bits = q.bitDepth { codec += " · \(bits)-bit" }
        codecValue.set(codec)
        rangeValue.set(q.dynamicRange ?? "—")

        audioFormatValue.set(q.audioCodec ?? "Measuring…")
        audioChannelsValue.set(q.channelLabel ?? "—")
        sampleRateValue.set(q.sampleRate > 0 ? String(format: "%.4g kHz", Double(q.sampleRate) / 1000) : "—")

        declaredValue.set(q.indicatedMbps > 0 ? String(format: "%.1f Mb/s", q.indicatedMbps) : "—")
        deliveredValue.set(q.deliveredMbps > 0 ? String(format: "%.1f Mb/s", q.deliveredMbps) : "Measuring…")
        droppedValue.set("\(q.droppedFrames)")
        switch serverVideoDirect {
        case .some(true): serverPathValue.set("Direct — bitstream untouched")
        case .some(false): serverPathValue.set("Re-encoding")
        case .none: serverPathValue.set("—")
        }

        if let claimed {
            claimLabel.text = "\(claimed.sourceLabel):  \(claimed.summary)"
        } else {
            claimLabel.text = nil
        }

        let (text, color) = verdict()
        verdictLabel.text = text
        verdictDot.backgroundColor = color
    }

    /// The reconciliation: measured pixels vs the source claim. Verified
    /// means the decoder itself confirms the numbers — not a guess.
    private func verdict() -> (String, UIColor) {
        let gray = UIColor(white: 0.45, alpha: 1)
        let green = UIColor(red: 0.22, green: 0.82, blue: 0.46, alpha: 1)
        let amber = UIColor(red: 0.98, green: 0.72, blue: 0.18, alpha: 1)

        guard measured.hasVideo else {
            return ("Measuring — values appear within a few seconds of playback.", gray)
        }
        let m = measured

        // VOD: reconcile pixels AND bitrate against the file analysis.
        // Resolution alone can't be trusted — a server re-encode at full 4K
        // passes the pixel check while gutting the bitrate, and a low-grade
        // source file is "4K" by pixels while looking nothing like it.
        if let claimed, let cw = claimed.width, let ch = claimed.height, cw > 0 {
            if serverVideoDirect == false {
                return ("The server is re-encoding this stream (currently \(m.width) × \(m.height)). " +
                        "Original is \(cw) × \(ch).", amber)
            }
            let sourceMbps = claimed.mbps ?? 0
            if m.width >= Int(Double(cw) * 0.98) {
                // Full resolution arriving — now check the bits are too.
                if sourceMbps > 1, m.deliveredMbps > 0.5,
                   m.deliveredMbps < sourceMbps * 0.55 {
                    return (String(format: "Full resolution, but only %.1f of the file's %.1f Mb/s is arriving — " +
                            "the server is re-encoding at \(m.width) × \(m.height) (quality cap or LAN not detected).",
                            m.deliveredMbps, sourceMbps), amber)
                }
                let codecMatches = claimed.videoCodec.flatMap { c in
                    m.videoCodec.map { $0.localizedCaseInsensitiveContains(c) || c.localizedCaseInsensitiveContains($0) }
                } ?? false
                var note: String
                if serverVideoDirect == true {
                    note = "Original quality — the file's video bitstream is playing untouched " +
                           "(\(m.width) × \(m.height), no re-encode; server-confirmed)."
                } else {
                    note = "Original quality verified — \(m.width) × \(m.height), full source resolution"
                    if codecMatches { note += ", same codec (bitstream copy)" }
                    note += "."
                }
                // Honesty about the ceiling: 4K pixels at a streaming-tier
                // bitrate is a compressed encode, and no delivery path can
                // add back what the encode threw away.
                if m.width >= 3200, sourceMbps > 1, sourceMbps < 18 {
                    note += String(format: " Note: the source file itself is a compressed 4K encode " +
                                   "(%.1f Mb/s — disc-grade 4K runs 40+). The file is the quality ceiling here.",
                                   sourceMbps)
                    return (note, amber)
                }
                return (note, green)
            }
            return ("Reduced from source — playing \(m.width) × \(m.height), file is \(cw) × \(ch). " +
                    "The server is re-encoding (remote quality cap).", amber)
        }

        // Live: reconcile against the channel's label.
        if let claimedClass = claimed?.resolutionClass, let measuredClass = m.resolutionClass {
            let match: Bool
            switch claimedClass {
            case "4K": match = m.width >= 3200
            case "FHD 1080p": match = m.width >= 1860
            case "HD 720p": match = m.width >= 1260
            default: match = true
            }
            if match {
                return ("Feed verified — labeled \(claimedClass), decoder confirms \(m.width) × \(m.height).", green)
            }
            return ("Label mismatch — channel claims \(claimedClass), actually \(m.width) × \(m.height) (\(measuredClass)). " +
                    "Try another feed from the Feeds tab.", amber)
        }

        return ("Verified by decoder — \(m.width) × \(m.height).", green)
    }

    private func makeColumn(_ header: String, rows: [QualityRow]) -> UIView {
        let title = UILabel()
        title.text = header.uppercased()
        title.font = AppTheme.font(18, weight: .bold)
        title.textColor = UIColor(white: 0.45, alpha: 1)
        let attr = NSAttributedString(string: header.uppercased(), attributes: [
            .font: AppTheme.font(18, weight: .bold),
            .foregroundColor: UIColor(white: 0.45, alpha: 1),
            .kern: 2.2
        ])
        title.attributedText = attr

        let stack = UIStackView(arrangedSubviews: [title] + rows)
        stack.axis = .vertical
        stack.spacing = 14
        stack.setCustomSpacing(20, after: title)
        return stack
    }
}

/// One "label  value" line in the Quality panel.
final class QualityRow: UIStackView {
    private let valueLabel = UILabel()

    init(_ label: String) {
        super.init(frame: .zero)
        axis = .horizontal
        spacing = 12

        let name = UILabel()
        name.text = label
        name.font = AppTheme.font(21)
        name.textColor = UIColor(white: 0.55, alpha: 1)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addArrangedSubview(name)

        valueLabel.font = AppTheme.font(21, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.textAlignment = .right
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addArrangedSubview(valueLabel)
    }

    required init(coder: NSCoder) { fatalError() }

    func set(_ text: String) { valueLabel.text = text }
}

// MARK: - Feeds panel (live TV)

/// "Feeds" tab in the live player's info panel — every quality variant the
/// provider carries for the current channel. Selecting one retunes; the
/// Quality tab then re-verifies the new feed's real numbers.
final class FeedsInfoViewController: UIViewController {

    private var feeds: [ChannelFeed] = []
    private var currentStreamId: Int
    private var hasSavedPick = false
    var onPick: ((ChannelFeed) -> Void)?
    var onAuto: (() -> Void)?

    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let emptyLabel = UILabel()

    init(currentStreamId: Int) {
        self.currentStreamId = currentStreamId
        super.init(nibName: nil, bundle: nil)
        title = "Feeds"
        preferredContentSize = CGSize(width: 0, height: 420)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()

        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        emptyLabel.text = "No alternate feeds found for this channel."
        emptyLabel.font = AppTheme.font(22)
        emptyLabel.textColor = UIColor(white: 0.5, alpha: 1)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 80),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: scroll.frameLayoutGuide.trailingAnchor)
        ])

        rebuild()
    }

    func update(feeds: [ChannelFeed], currentStreamId: Int, hasSavedPick: Bool = false) {
        self.feeds = feeds
        self.currentStreamId = currentStreamId
        self.hasSavedPick = hasSavedPick
        if isViewLoaded { rebuild() }
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !feeds.isEmpty else {
            stack.addArrangedSubview(emptyLabel)
            return
        }
        if feeds.count > 1 {
            stack.addArrangedSubview(makeAutoButton())
        }
        for feed in feeds.prefix(14) {
            stack.addArrangedSubview(makeButton(feed))
        }
    }

    /// "Auto" clears the remembered pick — tuning goes back to always
    /// choosing the best-ranked feed.
    private func makeAutoButton() -> UIButton {
        var config = UIButton.Configuration.plain()
        let text = NSMutableAttributedString(string: "Auto", attributes: [
            .font: AppTheme.font(24, weight: .semibold),
            .foregroundColor: UIColor.white
        ])
        text.append(NSAttributedString(string: "   Always tune the best feed available", attributes: [
            .font: AppTheme.font(19),
            .foregroundColor: UIColor(white: 0.5, alpha: 1)
        ]))
        if !hasSavedPick {
            text.append(NSAttributedString(string: "   ✓ ON", attributes: [
                .font: AppTheme.font(15, weight: .bold),
                .foregroundColor: UIColor(red: 0.22, green: 0.82, blue: 0.46, alpha: 1),
                .kern: 1.2
            ]))
        }
        let focusedText = NSMutableAttributedString(attributedString: text)
        focusedText.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: focusedText.length)) { value, range, _ in
            if let color = value as? UIColor {
                let white = color.cgColor.components?.first ?? 1
                if white > 0.5, color.cgColor.alpha > 0.6 {
                    focusedText.addAttribute(.foregroundColor, value: UIColor.black, range: range)
                }
            }
        }

        config.attributedTitle = AttributedString(text)
        config.background.backgroundColor = UIColor(white: 0.09, alpha: 1)
        config.background.cornerRadius = 12
        config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 22, bottom: 14, trailing: 22)

        let button = UIButton(configuration: config)
        button.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            c.attributedTitle = AttributedString(btn.isFocused ? focusedText : text)
            c.background.backgroundColor = btn.isFocused ? .white : UIColor(white: 0.09, alpha: 1)
            btn.configuration = c
        }
        button.addAction(UIAction { [weak self] _ in self?.onAuto?() }, for: .primaryActionTriggered)
        return button
    }

    private func makeButton(_ feed: ChannelFeed) -> UIButton {
        let isCurrent = feed.stream.streamId == currentStreamId
        var config = UIButton.Configuration.plain()

        let green = UIColor(red: 0.22, green: 0.82, blue: 0.46, alpha: 1)
        let amber = UIColor(red: 0.98, green: 0.72, blue: 0.18, alpha: 1)
        let text = NSMutableAttributedString(string: feed.displayLabel, attributes: [
            .font: AppTheme.font(24, weight: .semibold),
            .foregroundColor: feed.isVerified ? UIColor.white : UIColor(white: 0.75, alpha: 1)
        ])
        if let v = feed.verified {
            text.append(NSAttributedString(string: "  ✓ VERIFIED \(v.width)×\(v.height)", attributes: [
                .font: AppTheme.font(15, weight: .bold),
                .foregroundColor: green,
                .kern: 1.1
            ]))
            if feed.isMislabeled {
                text.append(NSAttributedString(string: "  LABELED \(feed.label.uppercased())", attributes: [
                    .font: AppTheme.font(15, weight: .bold),
                    .foregroundColor: amber,
                    .kern: 1.1
                ]))
            }
        } else {
            text.append(NSAttributedString(string: "  NOT YET VERIFIED", attributes: [
                .font: AppTheme.font(15, weight: .bold),
                .foregroundColor: UIColor(white: 0.45, alpha: 1),
                .kern: 1.1
            ]))
        }
        text.append(NSAttributedString(string: "   \(feed.stream.name)", attributes: [
            .font: AppTheme.font(19),
            .foregroundColor: UIColor(white: 0.5, alpha: 1)
        ]))
        if isCurrent {
            text.append(NSAttributedString(string: "   ● PLAYING", attributes: [
                .font: AppTheme.font(15, weight: .bold),
                .foregroundColor: AppTheme.liveRed,
                .kern: 1.2
            ]))
        }
        // Focused twin with dark text — the white focus pill was rendering
        // white-on-white.
        let focusedText = NSMutableAttributedString(attributedString: text)
        focusedText.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: focusedText.length)) { value, range, _ in
            if let color = value as? UIColor, color == .white || color.cgColor.alpha > 0.6,
               color != AppTheme.liveRed {
                let white = color.cgColor.components?.first ?? 1
                if white > 0.5 {
                    focusedText.addAttribute(.foregroundColor, value: UIColor.black, range: range)
                } else {
                    focusedText.addAttribute(.foregroundColor, value: UIColor(white: 0.35, alpha: 1), range: range)
                }
            }
        }

        config.attributedTitle = AttributedString(text)
        config.background.backgroundColor = UIColor(white: 0.09, alpha: 1)
        config.background.cornerRadius = 12
        config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 22, bottom: 14, trailing: 22)

        let button = UIButton(configuration: config)
        button.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            c.attributedTitle = AttributedString(btn.isFocused ? focusedText : text)
            c.background.backgroundColor = btn.isFocused ? .white : UIColor(white: 0.09, alpha: 1)
            btn.configuration = c
        }
        button.addAction(UIAction { [weak self] _ in
            guard !isCurrent else { return }
            self?.onPick?(feed)
        }, for: .primaryActionTriggered)
        return button
    }
}
