import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import SenseCore
// Blueprint: | `TurnSettle.swift` | `TurnSettle` enum; `recordDispatch`, `requestedResultIntent`, `takeStreamSuffix`, `transcriptRow` |

enum TurnSettle {
    static let dispatchWriteFailedNotice = "turn_settlement_failed"

    static func recordDispatch(_ call: TurnEngine.PreparedToolCall, result: JSONValue, surface: String, turn: Turn) async {
        await settle {
            let view = await ChatToolDispatchTracer.resultView(turn: turn, tool: call.ranCall.tool,
                input: call.ranCall.input, result: result, receiptID: nil, dataRoot: turn.dataRoot)
            var payload: [String: JSONValue] = [
                "invocationID": .string(call.invocationID), "callID": .string(call.pairedId), "tool": .string(call.ranCall.tool),
            ]
            payload["parentId"] = turn.act.map(JSONValue.string)
            payload["result_recovery"] = view.recovery
            do {
                if view.failed {
                    payload["result_retention_failed"] = .bool(true)
                    payload["receipt"] = .string(view.content)
                } else {
                    payload["receipt"] = try view.recovery ?? JSONValue.parse(Data(view.content.utf8))
                }
            } catch {
                payload["result_retention_failed"] = .bool(true)
                payload["receipt"] = .string("The redacted result could not be decoded. Inspect its effect before repeating it.")
            }
            let event = TurnTraceEvent(turnId: turn.id, kind: TurnTraceEvent.dispatchSettledKind,
                sessionId: ChatToolSessionInjection.currentSession(turn: turn), surface: surface, payload: .object(payload), turn: turn)
            let operation = "dispatch:\(turn.id):\(call.invocationID)"
            do {
                try await TurnTracePersistLane(dataRootOverride: turn.dataRoot).appendChecked(event, transitionId: operation)
                await CrossedMessage.settle(call, result: result, turn: turn)
            } catch {
                let cause = TurnTraceRedactor.redactText(error.localizedDescription)
                ModuleLog.app("[dispatch] settlement receipt for %@ in turn %@ was not confirmed: %@",
                              call.invocationID, turn.id, cause)
                let name = TurnTraceRedactor.redactText(TurnEngine.spokenName(call))
                let words = "Couldn't confirm the saved result of \(name) after its wait ended. "
                    + "Inspect its effects before repeating it."
                await turn.notices?(dispatchWriteFailedNotice, words)
            }
        }
    }

    static func requestedResultIntent(
        message: String, result: TurnEngineResult,
        sessionID: String, runID: String, surface: String,
        turn: Turn
    ) -> JSONValue? {
        guard result.completionState == .completed,
              turn.execution?.waitingForInteraction != true,
              turn.execution?.transcriptRowKind == nil,
              turn.rows.codexCompletion == nil, turn.origin?.authored != .agent else { return nil }
        guard turn.outstandingJobs.isEmpty else { return nil }
        if result.toolDispatches.contains(where: { dispatch in
            let ran = dispatch.ranCall.tool
            let input = dispatch.ranCall.input
            guard ["agent_message", "bot_run_once"].contains(ran),
                  case .object(let fields) = dispatch.result else { return false }
            if input["expects_reply"] == .bool(false) ||
                fields["automatic_return"] == .bool(false) { return false }
            if ran == "agent_message", case .string(let state)? = fields["state"] {
                return ["waiting", "sending", "working"].contains(state)
            }
            if fields["terminal"] == .bool(true) || fields["completed"] == .bool(true) ||
                fields["sent"] == .bool(false) { return false }
            let states = [fields["status"], fields["state"]].compactMap { field -> String? in
                if case .string(let value)? = field { return value }; return nil
            }
            return fields["queued"] == .bool(true) || states.contains {
                ["accepted", "enqueued", "queued", "joined", "running", "working", "in_progress", "waiting", "pending", "submitted", "delivering"].contains($0)
            }
        }) { return nil }
        let route = turn.replyRoute?.surface ?? surface
        let kind = AgentBridgeCompletionRoute.Kind(surface: route)
        guard kind != .callerResult, route != AgentConversationStore.heldReplySurface, kind == .local || kind == .ios else { return nil }
        var intent: [String: JSONValue] = [
            "eventId": .string("requested-result:" + runID),
            "sessionId": .string(sessionID), "runId": .string(runID),
            "surface": .string(route), "state": .string("pending"),
        ]
        intent["asked"] = asked(message).map(JSONValue.string)
        return .object(intent)
    }

    private static func asked(_ message: String) -> String? {
        guard !message.hasPrefix("[NativeAgent internal ") else { return nil }
        var words = (message.components(separatedBy: "\n\n[").first ?? message).trimmingCharacters(in: .whitespacesAndNewlines)
        if words.hasPrefix("["), let close = words.firstIndex(of: "]") { words = String(words[words.index(after: close)...]) }
        let line = TurnSecretRedactor.redactDisplayText(words).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : MemoryTextClip.wordClip(line, cap: 160)
    }

    static func takeStreamSuffix(turn: Turn) -> String? {
        guard let suffix = turn.execution?.takeStreamSuffix(), !suffix.isEmpty else { return nil }
        return suffix
    }

    static func transcriptRow(for reply: String, turn: Turn) -> (text: String, mechanicalRow: CognitiveMechanicalRowKind?) {
        let text = turn.execution?.transcriptReply(reply) ?? reply
        return (
            text,
            turn.execution?.transcriptReplyIsCardLane == true ? .cardLane : turn.execution?.transcriptRowKind
        )
    }
}
