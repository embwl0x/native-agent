import Foundation
import MindCore
// Blueprint: | `TurnEngineError.swift` | Typed turn failures and their recovery evidence; `beforeWork` is the cause of a turn that stopped before anything was sent |


public enum TurnEngineError: Error, LocalizedError {
    case personaLoadFailed(underlying: Error)
    case contextLoadFailed(underlying: Error)
    case toolCatalogLoadFailed(underlying: Error)
    case emptyMessage
    case streamInterrupted(partial: String, underlying: Error)
    case streamCancelled(partial: String, underlying: Error)
    case turnPartFailed(String)

    public var beforeWork: String? {
        switch self {
        case .personaLoadFailed, .contextLoadFailed: return errorDescription
        default: return nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .personaLoadFailed(let e):
            if case .underlying(let cause)? = e as? MemoryV2Error { return "I couldn't read my persona, so I did not answer: " + cause }
            return "I couldn't read my persona, so I did not answer: "
                + ((e as? LocalizedError)?.errorDescription ?? String(describing: e))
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
