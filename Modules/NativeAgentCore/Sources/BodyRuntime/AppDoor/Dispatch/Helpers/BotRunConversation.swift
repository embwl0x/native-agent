import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `BotRunConversation.swift` | Join only the same addressed check under the same permissions and recognize its whole answer in the asking turn |

public enum BotRunConversation {
    struct Occupied: Error {
        let row: AgentConversationRecord?
    }

    static func queued(_ receipt: BotRunReceipt, bot: UUID) throws -> JSONValue {
        guard receipt.accepted else { throw BotRunQueue.busy }
        return try BotRun(run: receipt.runID, bot: bot).answer(status: "queued")
    }

    typealias Dispatch = @Sendable () async throws -> JSONValue

    public static func enqueueRequestedCheck(botID: UUID, dataRoot: URL) async throws -> UUID {
        let bot = try BotDefinitionStore(dataRoot: dataRoot).get(botID)
        let envelope = TurnEnvelope.native("requested-helper-check").withDeliveryRoute(.init(surface: "chat"))
        let turn = Turn(dataRoot: dataRoot, session: bot.sessionID).with(\.envelope, envelope)
        let invocation = ChatToolInvocation()
        let result = try await dispatch(turn: turn, invocation: invocation, input: BotRunOnceArgs(id: botID.uuidString), surface: "chat",
                               scope: bot.sessionID, dataRoot: dataRoot) {
                let receipt = try BotRunQueue(dataRoot: dataRoot).enqueue(bot: botID, steeringSources: [], scope: .init(ancestry: invocation.botAncestry))
                return try queued(receipt, bot: botID)
            }
        guard case .object(let fields) = result, fields["automatic_return"] == .bool(true),
              case .string(let raw)? = fields["id"], let requestID = UUID(uuidString: raw) else {
            throw ToolFailureError("""
                The requested check has no confirmed return address. Retained outcome: \(result). Inspect that operation before requesting it again.
                """, effects: .unknown)
        }
        return requestID
    }

    static func dispatch(turn: Turn, invocation: ChatToolInvocation, input: BotRunOnceArgs, surface: String, scope: String,
                         dataRoot: URL, perform: Dispatch) async throws -> JSONValue {
        let definitions = BotDefinitionStore(dataRoot: dataRoot)
        let bot: BotDefinition
        do {
            if let question = input.question, question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw StandingBotsError.invalidValue("question must be a nonblank string")
            }
            bot = try botReference(input.id, definitions: definitions, dataRoot: dataRoot)
        } catch let error as ToolFailureError {
            throw error
        } catch {
            throw ToolFailureError(ChatToolOutcome.errorMessage(error), argumentPath: "$.id",
                accepted: "id: a helper UUID or exact name from bot.list; optional question: a nonblank string.", effects: .none)
        }
        guard !invocation.botAncestry.contains(bot.id) else {
            throw ToolFailureError(BotRunQueue.alreadyExecutingWords, effects: .none)
        }
        let store = AgentConversationStore(dataRoot: dataRoot)
        let agent = "bot-run:" + bot.id.uuidString
        let replyRoute = turn.replyRoute?.stringFields
        let identity: JSONValue = .array([
            input.question.map(JSONValue.string) ?? .null, .int(Int64(bot.briefVersion)), PeerDataTaint.carriedRecord(turn: turn),
            .string(turn.fileAccessCeiling.signatureMaterial),
            .array(invocation.botAncestry.map(\.uuidString).sorted().map(JSONValue.string))
        ])
        func signature(_ operation: String, run: UUID) throws -> JSONValue {
            .string(try JSONValue.array([.string(operation), .string(run.uuidString), identity]).serializedSHA256())
        }
        let row: AgentConversationRecord
        do {
            row = try store.begin(scopeSessionID: scope, agent: agent, name: bot.name,
                label: "Requested check", fresh: false, sourceSurface: surface, fingerprint: nil, replyRoute: replyRoute,
                steeredBy: turn.peerSteering?.checkpointSources ?? [], cause: turn.id, ownWork: turn.ownWork)
        } catch let occupied as Occupied {
            guard let old = occupied.row, old.automaticRead, old.sourceSurface == surface, old.replyRoute == replyRoute,
                  let check = old.requestedCheck, check.bot == bot.id,
                  try old.readInput?["request"] == signature(old.operationID, run: check.run) else { throw BotRunQueue.busy }
            var run = BotRun(run: check.run, bot: bot.id, detail: "I’ll bring this same check back here. No second run.")
            run.agentName = bot.name
            run.automaticReturn = true
            run.returnSession = scope
            return try run.answer(status: "joined")
        }
        let result: JSONValue
        do { result = try await perform() }
        catch {
            let underlying = error
            do {
                _ = try store.update(id: row.id, operationID: row.operationID) {
                    $0.phase = "attention"; $0.deliveryState = "interrupted"
                    $0.receipt = .object(["status": .string("interrupted"),
                        "detail": .string(ChatToolOutcome.errorMessage(underlying))])
                }
            } catch {
                throw bookkeepingFailure(rowID: row.id, operationID: row.operationID,
                    outcome: ChatToolOutcome.failure(error: underlying, tool: "bot_run_once"), error: error)
            }
            throw underlying
        }
        let reply = ToolResult(result)
        guard case .object(let fields) = result, let status = fields["status"]?.stringValue, reply.status == status,
              status == "queued",
              case .string(let returnedBot)? = fields["bot_id"], UUID(uuidString: returnedBot) == bot.id,
              case .string(let request)? = fields["id"], let requestID = UUID(uuidString: request) else {
            do {
                _ = try store.update(id: row.id, operationID: row.operationID) {
                    $0.phase = "attention"; $0.deliveryState = "not_registered"; $0.receipt = result
                }
            } catch { throw bookkeepingFailure(rowID: row.id, operationID: row.operationID, outcome: result, error: error) }
            return result
        }
        var run = BotRun(run: requestID, bot: bot.id, detail: "I’ll bring the result back here and save it on the shelf.")
        run.automaticReturn = true
        do {
            let key = try signature(row.operationID, run: requestID)
            _ = try store.update(id: row.id, operationID: row.operationID) {
                $0.phase = "waiting"; $0.automaticRead = true; $0.nextReadAt = Date()
                $0.name = bot.name
                $0.conversationID = "bot:" + bot.id.uuidString
                $0.readInput = ["agent": .string("bot:" + bot.id.uuidString), "message_id": .string(requestID.uuidString), "request": key]
                $0.receipt = result
            }
            run.agentName = bot.name
            run.returnSession = scope
        } catch {
            run.automaticReturn = false
            run.conversationID = row.id
            run.bookkeepingError = ChatToolOutcome.errorMessage(error)
            run.detail = "The run was accepted, but its return address could not be saved. Read the exact saved result later; do not queue the check again."
        }
        return try run.answer(status: status, fields)
    }

    static func openedCheck(tool: String, result: JSONValue) -> String? {
        guard tool == "app" || tool == "shelf_entry", let fields = result.objectValue, fields["status"] == .string("ok") else { return nil }
        if tool == "shelf_entry", fields["run_status"] == .string("completed") { return fields["id"]?.stringValue }
        guard tool == "app", fields["execution"] == .string("executed"),
              let calls = fields["calls"]?.arrayValue else { return nil }
        let reads = calls.filter { $0.objectValue?["call"] == .string("bot.reply") }
        guard reads.count == 1, let call = reads.first?.objectValue, call["status"] == .string("ok"),
              call["execution"] == .string("executed") else { return nil }
        return call["ids"]?.objectValue?["id"]?.stringValue
    }

    static func answered(_ calls: [TurnEngineResult.ToolDispatchRecord], in session: String, dataRoot: URL) {
        for (index, call) in calls.enumerated() where call.ranCall.tool == "bot_run_once" {
            guard let queued = call.result.objectValue, queued["automatic_return"] == .bool(true),
                  queued["return_session"] == .string(session), queued["status"] == .string("queued"),
                  let bot = queued["bot_id"]?.stringValue, let run = queued["id"]?.stringValue else { continue }
            let reads = calls.dropFirst(index + 1).filter {
                $0.allowsReadBack && openedCheck(tool: $0.ranCall.tool, result: $0.result) == run
            }
            guard !reads.isEmpty else { continue }
            let store = AgentConversationStore(dataRoot: dataRoot)
            do {
                try store.locked { rows, committed in
                    guard let i = rows.firstIndex(where: {
                        $0.scopeSessionID == session && $0.agent == "bot-run:" + bot && $0.completedCheck?.run.uuidString == run
                    }), rows[i].shownInline == nil else { return }
                    let saved = rows[i].sendEvidence
                    guard saved["reply_truncated"] == .bool(false), saved["artifacts"] == nil, saved["artifacts_truncated"] == nil,
                          saved["approval_id"] == nil, let answer = saved["reply"]?.nonblankString,
                          reads.contains(where: { read in
                              let key = read.ranCall.tool == "shelf_entry" ? "answer" : "returned"
                              return shows(answer, in: read.result.objectValue?[key])
                          }) else { return }
                    rows[i].shownInline = rows[i].operationID + ":ready"
                    try store.save(rows, committed: committed)
                }
            } catch {
                nativeLog("Requested helper return remains due. Could not record the inline reply: %@", error.localizedDescription)
            }
        }
    }

    private static func shows(_ answer: String, in value: JSONValue?, named: Bool = false) -> Bool {
        switch value {
        case .array(let items): return items.contains { shows(answer, in: $0, named: true) }
        case .object(let fields): return fields["answer"] == .string(answer)
        case .string(let text):
            if !named, text == answer { return true }
            guard text.hasPrefix("{") else { return false }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            guard let quoted = try? encoder.encode(answer) else { return false }
            return text.contains("\"answer\":" + String(decoding: quoted, as: UTF8.self))
        default: return false
        }
    }

    private static func bookkeepingFailure(rowID: String, operationID: String, outcome: JSONValue, error: Error) -> ToolFailureError {
        ToolFailureError("""
            Helper outcome: \(outcome). Conversation \(rowID), operation \(operationID) remains unsettled: \(ChatToolOutcome.errorMessage(error)). \
            Inspect that operation; do not queue it again.
            """, effects: .unknown)
    }
}
