import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+WorkSettled.swift` | When a turn the agent came back to is over: words are owed only to someone waiting, and settling the piece it opened for ends it |

extension TurnEngine {
    static func hasWorkBehind(_ stem: TurnStem) -> Bool {
        guard let opening = stem.part.log.first?.objectValue?["event"]?.objectValue, opening["type"] == .string("message"),
              opening["attended"]?.objectValue == nil, opening["door"] == .string(Attention.stream),
              !stem.tally.previousRoundFailed, !awaitsWords(stem) else { return false }
        return !stem.tally.dispatches.isEmpty
            || opening["wake"]?.objectValue?["kind"] == .string(Happening.Kind.returned.rawValue)
    }

    func workIsSettled(_ stem: TurnStem) async throws -> Bool {
        guard let wake = stem.turn[WorkConversation.Wake.self], !stem.tally.dispatches.isEmpty, !stem.tally.previousRoundFailed,
              stem.turn.execution?.waitingForApproval != true, stem.turn.execution?.waitingInteraction == nil,
              !Self.awaitsWords(stem) else { return false }
        if wake.answerOwed, !Self.saidSomething(stem) { return false }
        let state = try await DeskStore(dataRoot: stem.turn.dataRoot).liveState()
        return MyQueue.isSettled(state.items.first { $0.handle == wake.item.handle }, openedOn: wake.item)
    }

    private static func saidSomething(_ stem: TurnStem) -> Bool {
        stem.voice.answered
    }

    private static func awaitsWords(_ stem: TurnStem) -> Bool {
        !saidSomething(stem) && stem.part.log.contains { row in
            guard let row = row.objectValue, row["arrival"] != nil else { return false }
            return row["event"]?.objectValue?["door"] != .string(Attention.stream)
        }
    }
}
