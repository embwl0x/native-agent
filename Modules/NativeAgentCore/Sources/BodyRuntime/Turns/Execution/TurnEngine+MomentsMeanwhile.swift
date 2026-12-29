import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+MomentsMeanwhile.swift` | What settled here and elsewhere reaches the next round once. A return meets the asking conversation again before giving its answer |

extension TurnEngine {
    func momentsSettledMeanwhile(_ stem: TurnStem) async throws {
        guard stem.sessionId != nil, let root = remPinsDataRoot,
              let lineage = stem.wire.resolvedTurnContext.historyReplaySpec?.strand else { return }
        stem.owed.momentsMet.opened(lineage)
        let lines = try await meet(stem, in: root)
        guard !lines.isEmpty else { return }
        Self.appendMeetings(lines, heading: "Settled since this turn began", to: &stem.wire.conversation)
    }

    private static func appendMeetings(_ groups: [String], heading: String, to messages: inout [LLMMessage]) {
        for group in groups {
            if messages.last?.role == .user { messages.append(.separating(.user)) }
            messages.append(.user(heading + ":\n" + group))
        }
    }

    private func meet(_ stem: TurnStem, in root: URL, destination: String? = nil) async throws -> [String] {
        let met = stem.owed.momentsMet
        let session = destination ?? stem.sessionId
        do {
            let settled = try await met.read(stem.turn, in: destination)
            let lines = try settled.lines(in: root)
            guard !lines.isEmpty else { return [] }
            met.record(settled)
            TurnTraceBus.fireFromContext(kind: "context.moments", sessionId: session,
                payload: .object(["runs": .array(settled.runs.sorted().map(JSONValue.string)), "characters": .int(Int64(lines.reduce(0) { $0 + $1.count }))]),
                turn: stem.turn)
            return lines
        } catch {
            if error is CancellationError { throw error }
            let cause = (error as? SessionStrand.Unreadable)?.cause ?? error
            TurnTraceBus.fireFromContext(kind: "context.moments", sessionId: session,
                payload: .object(["unavailable": .string(cause.localizedDescription)]), turn: stem.turn)
            return []
        }
    }

    func crossedReturn(_ stem: TurnStem, withdrawingTo base: String) async throws -> Bool {
        guard let speech = stem.turn[ChatTurnSteering.Speech.self] else { return false }
        try await speech.enter(stoppingAt: stem.cancelFlagPath)
        let lines = try await meet(stem, in: stem.turn.dataRoot, destination: speech.session)
        guard !lines.isEmpty else { return false }
        speech.leave()
        stem.voice.visibleText = base
        stem.voice.awaitAnswer()
        await stem.turn.replyChoices?.withdraw(for: stem.turn)
        Self.appendMeetings(lines, heading: "Just said in the asking conversation", to: &stem.wire.conversation)
        return true
    }
}
