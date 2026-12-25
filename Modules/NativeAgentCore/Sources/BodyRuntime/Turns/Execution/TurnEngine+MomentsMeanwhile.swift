import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+MomentsMeanwhile.swift` | What settled elsewhere since this turn's opening, told once, after the round it settled in; a room that cannot be read now is left for the next opening, which says so |

extension TurnEngine {
    func momentsSettledMeanwhile(_ stem: TurnStem) async throws {
        guard let sessionId = stem.sessionId, let root = remPinsDataRoot,
              let lineage = stem.wire.resolvedTurnContext.historyReplaySpec?.strand else { return }
        do {
            guard let strand = try SessionStrand.view(from: sessionId, dataRoot: root, turn: stem.turn) else { return }
            let met = stem.owed.momentsMet, reader = SessionHistoryReader(dataRoot: root)
            let settled = try await strand.settled(since: lineage, besides: met, reader: reader)
            let lines = try settled.rows.compactMap { row -> String? in
                guard let shown = try SessionHistoryPromptRenderer.renderable(row, dataRoot: root) else { return nil }
                return shown.isTool ? shown.wire : "[" + shown.speaker + "] " + shown.wire
            }
            guard !lines.isEmpty else { return }
            Self.appendStructuredUserNudge("Settled elsewhere since this turn began:\n" + lines.joined(separator: "\n"), to: &stem.wire.conversation)
            stem.owed.momentsMet.formUnion(settled.runs)
            TurnTraceBus.fireFromContext(kind: "context.moments", sessionId: sessionId,
                payload: .object(["runs": .array(settled.runs.sorted().map(JSONValue.string)), "characters": .int(Int64(lines.reduce(0) { $0 + $1.count }))]),
                turn: stem.turn)
        } catch {
            if error is CancellationError { throw error }
            TurnTraceBus.fireFromContext(kind: "context.moments", sessionId: sessionId,
                payload: .object(["unavailable": .string(error.localizedDescription)]), turn: stem.turn)
        }
    }
}
