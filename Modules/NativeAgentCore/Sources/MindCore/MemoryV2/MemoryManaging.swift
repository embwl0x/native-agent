import PersistenceCore
import DeskCore
import NativeAgentCore
// Blueprint: | `MemoryManaging.swift` | Memory judgment port for the after-turn interpreter |

public protocol MemoryManaging: Sendable {
    /// The judging route as it stands now: surface, provider account and model; nil when the route cannot be read.
    func judgmentRouteKey() async -> String?
    func interpret(_ request: MemoryManagerRequest, context: AfterTurnContext?,
                   factsEnabled: Bool, call: LLMCall) async throws -> AfterTurnInterpretation?
    func capturePromises(_ promises: [MemoryManagerPromise], reply: String,
                         open: [DeskItem], call: LLMCall) async throws
        -> [MemoryManagerPromiseCapture]
    func relevantRecallIDs(query: String, candidates: [MemoryManagerExistingMemory], generation: String?, topK: Int?, turn: Turn?) async
        -> Result<Set<String>, AfterTurnMemoryFailure>
}
