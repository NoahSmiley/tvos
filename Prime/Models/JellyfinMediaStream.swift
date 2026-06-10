import Foundation

struct JellyfinMediaStream: Codable {
    let type: String?
    let displayTitle: String?

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case displayTitle = "DisplayTitle"
    }
}
