import Foundation
// Blueprint: | `PersonaWriteError.swift` | Checked persona write refusals |

public enum PersonaWriteError: Error, LocalizedError, Equatable {
    case unknownDocument(String)
    case ioFailure(String)
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case .unknownDocument(let id):   return "Unknown personality document: \(id)"
        case .ioFailure(let m):          return m
        case .invalidInput(let m):       return m
        }
    }
}
