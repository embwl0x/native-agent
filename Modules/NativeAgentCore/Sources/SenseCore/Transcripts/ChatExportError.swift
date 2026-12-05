import Foundation
// Blueprint: | `ChatExportError.swift` | Transcript export failures |

public enum ChatExportError: LocalizedError {
    case noActiveSession
    case noMessages
    case downloadsUnavailable

    public var errorDescription: String? {
        switch self {
        case .noActiveSession:
            return "No active session to export"
        case .noMessages:
            return "No messages to export"
        case .downloadsUnavailable:
            return "Could not locate Downloads folder"
        }
    }
}
