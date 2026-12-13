import Foundation
// Blueprint: | `QuietSettingError.swift` | Typed Settings command failures |

public enum QuietSettingError: Error, LocalizedError {
    case badValue(String)
    case unavailable(String)
    case users(String)
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .badValue(let detail): return detail
        case .unavailable(let detail): return detail
        case .users(let detail): return detail
        case .unreadable(let detail): return detail
        }
    }
}
