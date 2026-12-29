import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+WorkSettled.swift` | Settled work can end the turn once anyone waiting has an answer. A routed return with only commentary still gets to draft its answer |

extension TurnEngine {
    static func hasWorkBehind(_ stem: TurnStem) -> Bool {
        guard !stem.tally.previousRoundFailed, !awaitsWords(stem) else { return false }
        if stem.routed { return true }
        guard let opening = stem.part.log.first?.objectValue?["event"]?.objectValue, opening["type"] == .string("message"),
              opening["attended"]?.objectValue == nil, opening["door"] == .string(Attention.stream) else { return false }
        return !stem.tally.dispatches.isEmpty
            || opening["wake"]?.objectValue?["kind"] == .string(Happening.Kind.returned.rawValue)
    }

    func workIsSettled(_ stem: TurnStem) async throws -> Bool {
        guard let wake = stem.turn[WorkConversation.Wake.self], !stem.tally.dispatches.isEmpty, !stem.tally.previousRoundFailed,
              stem.turn.execution?.waitingForApproval != true, stem.turn.execution?.waitingInteraction == nil,
              !Self.awaitsWords(stem) else { return false }
        if stem.routed, !stem.answered { return false }
        let state = try await DeskStore(dataRoot: stem.turn.dataRoot).liveState()
        return MyQueue.isSettled(state.items.first { $0.handle == wake.item.handle }, openedOn: wake.item)
    }

    private static func awaitsWords(_ stem: TurnStem) -> Bool {
        !stem.answered && stem.part.log.contains { row in
            guard let arrival = row.objectValue?["arrival"]?.objectValue else { return false }
            guard arrival["workReturn"] == nil || arrival["workReturn"] == .bool(true),
                  let batch = arrival["attentionBatch"]?.nonblankString, batch.hasPrefix("return:") else { return true }
            return arrival["run"] != .string(CausalTransitionEvidence.opaqueIdentity(batch))
        }
    }
}
