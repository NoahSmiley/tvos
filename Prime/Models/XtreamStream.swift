import Foundation

/// Only the fields the app reads. The provider sends many more (num,
/// stream_type, tv_archive, …) — decoding them was pure overhead, and the
/// non-optional ones broke the whole array when a provider omitted them.
struct XtreamStream: Codable, Identifiable {
    let name: String
    let streamId: Int
    let streamIcon: String?
    let categoryId: String?

    var id: Int { streamId }

    enum CodingKeys: String, CodingKey {
        case name
        case streamId = "stream_id"
        case streamIcon = "stream_icon"
        case categoryId = "category_id"
    }
}
