import Foundation

struct XtreamCategory: Codable, Identifiable {
    let categoryId: String
    let categoryName: String

    var id: String { categoryId }

    enum CodingKeys: String, CodingKey {
        case categoryId = "category_id"
        case categoryName = "category_name"
    }
}
