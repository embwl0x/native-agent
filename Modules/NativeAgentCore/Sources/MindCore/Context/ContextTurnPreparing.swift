import Foundation
import NativeAgentCore
// Blueprint: | `ContextTurnPreparing.swift` | Turn context preparation port and checked failure |

public protocol ContextTurnPreparing: Sendable {
    func contextFlowMode() async throws -> ContextFlowMode
    func rehearseContextTurn(_ request: ContextTurnRequest) async throws
    func beginQueryEmbedding(_ text: String, incoming: (turn: Turn, ownWords: String?)?) async -> ContextQueryEmbeddingTicket?
    func prepareContextTurn(_ request: ContextTurnRequest, turn: Turn) async throws -> ContextPreparedTurn
}

public extension ContextTurnPreparing {
    func beginQueryEmbedding(_ text: String, incoming: (turn: Turn, ownWords: String?)?) async -> ContextQueryEmbeddingTicket? {
        nil
    }
}

public enum ContextTurnPreparationError: Error, Equatable, Sendable, LocalizedError {
    case coordinatorNotStarted
    case generationUnavailable
    case kernelUnavailable(surface: ContextSurface, personaIDHint: String?)
    case personaSelectionUnavailable

    public var errorDescription: String? {
        switch self {
        case .coordinatorNotStarted: "Context Flow has not started"
        case .generationUnavailable: "Context Flow has no published context yet; it is building one on its own, so retry shortly"
        case .kernelUnavailable(let surface, let personaID):
            "no persona context is built for \(surface.rawValue) (persona \(personaID ?? "default"))"
        case .personaSelectionUnavailable:
            "The selected persona is still being prepared; it applies on its own, so retry shortly."
        }
    }
}
