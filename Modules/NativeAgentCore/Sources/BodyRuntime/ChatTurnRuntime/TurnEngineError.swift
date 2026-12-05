import Foundation
// Blueprint: | `TurnEngineError.swift` | Typed turn failures and their recovery evidence |


public enum TurnEngineError: Error, LocalizedError {
    case personaLoadFailed(underlying: Error)
    /// Preparation failure ends the turn with its cause and remedy; no stand-in prompt can replace required context.
    case contextLoadFailed(underlying: Error)
    /// A catalog read failure ends the turn; partial or empty tools cannot stand in for unavailable descriptors.
    case toolCatalogLoadFailed(underlying: Error)
    case emptyMessage
    case streamInterrupted(partial: String, underlying: Error)
    /// User Stop preserves partial prose with cancelled:true and rethrows CancellationError.
    case streamCancelled(partial: String, underlying: Error)
    case turnPartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .personaLoadFailed(let e):
            return "persona load failed: " + ((e as? LocalizedError)?.errorDescription ?? String(describing: e))
        case .contextLoadFailed(let e):
            return "I couldn't load my context for this reply: "
                + ((e as? LocalizedError)?.errorDescription ?? String(describing: e))
                + ". Open Diagnostics → Doctor and follow the Context Flow check, then send again."
        case .toolCatalogLoadFailed(let e):
            return "I couldn't load my tools: "
                + ((e as? LocalizedError)?.errorDescription ?? String(describing: e))
        case .emptyMessage: return "userMessage was empty or whitespace-only"
        case .streamInterrupted(_, let underlying):
            return (underlying as? LocalizedError)?.errorDescription ?? String(describing: underlying)
        case .streamCancelled(_, let underlying):
            return (underlying as? LocalizedError)?.errorDescription ?? String(describing: underlying)
        case .turnPartFailed(let why):
            return """
                turn_part_failed: \(why) The shipped turn part also failed. Read app {action:\"trace.recent\"} for the failing step; repair that \
                cause before starting new work. This turn ended incomplete.
                """
        }
    }
}
