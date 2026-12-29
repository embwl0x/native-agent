import Foundation
import PersistenceCore
import DeskCore
import NativeAgentCore
// Blueprint: | `MemoryManaging.swift` | Memory judgment port for the after-turn interpreter |

public protocol MemoryManaging: Sendable {
    func judgmentAdmission() async throws -> ModelAdmission
    func interpret(_ request: MemoryManagerRequest, context: AfterTurnContext?,
                   factsEnabled: Bool, admitted: ModelAdmission, call: LLMCall) async throws -> AfterTurnInterpretation?
    func bindPromise(_ promise: MemoryManagerPromise, to step: DeskStep, exchange: CognitiveMomentTurn, store: DeskStore, turn: Turn) async throws -> DeskStep
    func capturePromises(_ promises: [MemoryManagerPromise],
                         open: [DeskItem], closed: [JSONValue], complaint: String?, admitted: ModelAdmission, call: LLMCall) async throws
        -> [MemoryManagerPromiseCapture]
}
