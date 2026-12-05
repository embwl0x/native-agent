import Foundation
// Blueprint: | `RuntimeReadError.swift` | `RuntimeReadError`: unreadable feed detail shared by checked runtime readers |

public enum RuntimeReadError: LocalizedError, Equatable {
    case unreadableFeed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFeed(let detail):
            return detail
        }
    }
}
