import Foundation

struct XtreamEPGEntry: Codable {
    let id: String
    let title: String
    let start: String
    let end: String
    let description: String?
    let streamId: String?

    enum CodingKeys: String, CodingKey {
        case id, title, start, end, description
        case streamId = "stream_id"
    }

    var decodedTitle: String {
        guard let data = Data(base64Encoded: title),
              let str = String(data: data, encoding: .utf8) else { return title }
        return str
    }

    /// Synopsis for the Live TV billboard; nil when the provider sends none.
    var decodedDescription: String? {
        guard let description, !description.isEmpty else { return nil }
        guard let data = Data(base64Encoded: description),
              let str = String(data: data, encoding: .utf8) else { return description }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var minutesRemaining: Int? {
        guard let endDate = XtreamAPI.epgDateFormatter.date(from: end) else { return nil }
        let remaining = endDate.timeIntervalSince(Date())
        guard remaining > 0 else { return nil }
        return Int(remaining / 60)
    }
}
