import Foundation

enum XtreamError: LocalizedError {
    case invalidURL
    case invalidResponse
    case unauthorized
    case forbidden
    case httpError(statusCode: Int)
    case decodingError(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Xtream API URL"
        case .invalidResponse: return "Invalid response from server"
        case .unauthorized: return "Xtream credentials rejected (401)"
        case .forbidden: return "Xtream access forbidden (403)"
        case .httpError(let statusCode): return "HTTP error \(statusCode)"
        case .decodingError(let error): return "Decoding error: \(error.localizedDescription)"
        }
    }
}
