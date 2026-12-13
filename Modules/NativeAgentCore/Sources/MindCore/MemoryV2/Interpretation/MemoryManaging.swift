import PersistenceCore
import DeskCore
import NativeAgentCore
// Blueprint: | `MemoryManaging.swift` | Memory judgment port for the after-turn interpreter |

public protocol MemoryManaging: Sendable {
    func judgmentAdmission() async throws -> ModelAdmission
    func interpret(_ request: MemoryManagerRequest, context: AfterTurnContext?,
                   factsEnabled: Bool, admitted: ModelAdmission, call: LLMCall) async throws -> AfterTurnInterpretation?
    func capturePromises(_ promises: [MemoryManagerPromise], reply: String,
                         open: [DeskItem], closed: [JSONValue], complaint: String?, admitted: ModelAdmission, call: LLMCall) async throws
        -> [MemoryManagerPromiseCapture]
    func relevantRecallIDs(query: String, candidates: [MemoryManagerExistingMemory], generation: String?, topK: Int?, turn: Turn?) async
        -> Result<Set<String>, AfterTurnMemoryFailure>
}
