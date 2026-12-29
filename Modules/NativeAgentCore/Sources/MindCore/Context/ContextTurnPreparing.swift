import Foundation
import NativeAgentCore
// Blueprint: | `ContextTurnPreparing.swift` | Turn context preparation port and checked failure |

public protocol ContextTurnPreparing: Sendable {
    func selected(_ candidates: [ContextAtomDraft], hearing words: String, rarity: [String: Double], reading: ContextQueryEmbeddingValue) async throws -> Set<ContextAtomID>
    func contextFlowMode() async throws -> ContextFlowMode
    func standReady(_ request: ContextTurnRequest) async
    func beginQueryEmbedding(_ text: String, incoming: Turn?) async -> ContextQueryEmbeddingTicket?
    func prepareContextTurn(_ request: ContextTurnRequest, turn: Turn) async throws -> ContextPreparedTurn
}

public extension ContextTurnPreparing {
    func beginQueryEmbedding(_ text: String, incoming: Turn?) async -> ContextQueryEmbeddingTicket? {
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
