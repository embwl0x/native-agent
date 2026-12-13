import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `CognitiveRuntimeProviding.swift` | Runtime port for attention, prepared cognition and turn presentation |

public protocol CognitiveRuntimeProviding: Sendable {
    func observe(_ event: CognitiveEvent) async
    func prepareTurnProjection(_ request: CognitiveCapsuleRequest, turn: Turn) async -> CognitionAtTurn
    func commitTurnProjection(
        _ projection: CognitionAtTurn,
        request: CognitiveCapsuleRequest,
        turn: Turn
    ) async
    func commitReplyFeeling(_ projection: CognitionAtTurn, request: CognitiveCapsuleRequest) async
    func attentionSignals(at date: Date) -> CognitiveAttentionSignals?
}
