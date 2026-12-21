import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BotRunConversation.swift` | Preserve the initiating turn’s steering and recognize a requested check returned whole in its asking turn |

public enum BotRunConversation {
    typealias Dispatch = @Sendable () async throws -> JSONValue

    public static func enqueueRequestedCheck(botID: UUID, dataRoot: URL) async throws -> UUID {
        let bot = try BotDefinitionStore(dataRoot: dataRoot).get(botID)
        let envelope = TurnEnvelope.native("requested-helper-check").withDeliveryRoute(.init(surface: "chat"))
        let turn = Turn(dataRoot: dataRoot, session: bot.sessionID).with(\.envelope, envelope)
        let invocation = ChatToolInvocation()
        let result = try await dispatch(turn: turn, invocation: invocation, input: BotRunOnceArgs(id: botID.uuidString), surface: "chat",
                               scope: bot.sessionID, dataRoot: dataRoot) {
                let receipt = try BotRunQueue(dataRoot: dataRoot).enqueue(bot: botID, steeringSources: [], scope: .init(ancestry: invocation.botAncestry))
                return .object(["status": .string(receipt.accepted ? "queued" : "joined"), "id": .string(botID.uuidString),
                                "requestId": .string(receipt.runID.uuidString)])
            }
        guard case .object(let fields) = result, fields["automatic_return"] == .bool(true),
              case .string(let raw)? = fields["requestId"], let requestID = UUID(uuidString: raw) else {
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
            bot = try definitions.get(botReference(input.id, definitions: definitions, dataRoot: dataRoot))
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
        if let old = try store.find(scopeSessionID: scope, agent: agent, label: "Requested check"),
           ["sending", "waiting"].contains(old.phase) || old.deliveryState == "delivering" {
            if old.automaticRead {
                guard case .string(let request)? = old.readInput?["message_id"], UUID(uuidString: request) != nil else {
                    throw ToolFailureError("""
                        The earlier check has no exact run reference. Inspect the helper's saved work; no second check was queued.
                        """, effects: .none)
                }
                return .object(["status": .string("joined"), "with": .string(bot.name),
                    "id": .string(bot.id.uuidString), "requestId": .string(request),
                    "automatic_return": .bool(true), "return_session": .string(old.scopeSessionID),
                    "read_with": .object(["action": .string("bot.reply"), "args": .object([
                        "id": .string(request), "bot_id": .string(bot.id.uuidString)])]),
                    "detail": .string("""
                        Joined run \(request). Its result will return to conversation \(old.scopeSessionID) and be saved on the helper's shelf; no \
                        second check was queued.
                        """)])
            }
            _ = try store.update(id: old.id, operationID: old.operationID) {
                $0.phase = "attention"; $0.deliveryState = "interrupted"
                $0.receipt = .object(["status": .string("interrupted"),
                    "detail": .string("The earlier check's queue acknowledgement was interrupted. No run was repeated.")])
            }
            return .object(["status": .string("interrupted"), "with": .string(bot.name),
                "detail": .string("""
                    The earlier check's queue acknowledgement was interrupted. Its result is not confirmed, and no new run was queued. Check the \
                    bot's saved work before requesting another check.
                    """)])
        }
        let replyRoute = turn.replyRoute.map { route in
            ["surface": route.surface, "destinationId": route.destinationId,
             "threadId": route.threadId, "sourceKey": route.sourceKey,
             "replyTo": route.replyTo, "correlationId": route.correlationId].compactMapValues { $0 }
        }
        let row = try store.begin(scopeSessionID: scope, agent: agent, name: bot.name,
            label: "Requested check", fresh: false, sourceSurface: surface, fingerprint: nil, replyRoute: replyRoute, steeredBy: turn.peerSteering?.checkpointSources ?? [])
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
        guard case .object(var fields) = result, reply.status == fields["status"]?.stringValue,
              reply.said("queued") || reply.said("joined"),
              case .string(let returnedBot)? = fields["id"], UUID(uuidString: returnedBot) == bot.id,
              case .string(let request)? = fields["requestId"], let requestID = UUID(uuidString: request) else {
            do {
                _ = try store.update(id: row.id, operationID: row.operationID) {
                    $0.phase = "attention"; $0.deliveryState = "not_registered"; $0.receipt = AgentConversationStore.cacheReceipt(result)
                }
            } catch { throw bookkeepingFailure(rowID: row.id, operationID: row.operationID, outcome: result, error: error) }
            return result
        }
        do {
            _ = try store.update(id: row.id, operationID: row.operationID) {
                $0.phase = "waiting"; $0.automaticRead = true; $0.nextReadAt = Date()
                $0.name = bot.name
                $0.conversationID = "bot:" + bot.id.uuidString
                $0.readInput = ["agent": .string("bot:" + bot.id.uuidString), "message_id": .string(requestID.uuidString)]
                $0.receipt = AgentConversationStore.cacheReceipt(result)
            }
            fields["with"] = .string(bot.name)
            fields["automatic_return"] = .bool(true)
            fields["return_session"] = .string(scope)
            fields["detail"] = .string("""
                \(reply.said("joined") ? "Joined" : "Queued") run \(requestID.uuidString). Its result will return to conversation \
                \(scope) and be saved on the helper's shelf; you can keep talking in the meantime.
                """)
        } catch {
            fields["automatic_return"] = .bool(false)
            fields["conversation_id"] = .string(row.id)
            fields["operation_id"] = .string(row.operationID)
            fields["bookkeeping_error"] = .string(ChatToolOutcome.errorMessage(error))
            fields["detail"] = .string("""
                The run was accepted, but its return address could not be saved. Read the exact saved result later; do not queue the check again.
                """)
        }
        return .object(fields)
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
                  let bot = queued["id"]?.stringValue, let run = queued["requestId"]?.stringValue else { continue }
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
