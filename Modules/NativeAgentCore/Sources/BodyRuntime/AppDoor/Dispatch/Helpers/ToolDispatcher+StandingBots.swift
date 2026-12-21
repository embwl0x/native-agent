import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import DeskCore
import SenseCore
// Blueprint: | `ToolDispatcher+StandingBots.swift` | Helper definitions and status, including check counts and latest coverage apart from conversation replies |

extension ToolDispatcher {
    func impl_standingBots(_ context: ActionContext, _ input: StandingBotCall) async throws -> JSONValue {
        let (turn, invocation, tool, surface) = (context.turn, context.invocation, context.tool, context.surface)
        let definitions = BotDefinitionStore(dataRoot: dataRoot)
        let shelf = ShelfStore(dataRoot: dataRoot)
        let progress = BotCallProgress()
        do {
            switch input {
            case .ask(let args):
                return try await standingBotAsk(turn: turn, invocation: invocation, args: args, definitions: definitions, progress: progress)
            case .create(let args):
                recordBotCadenceShim(args.settings)
                let candidate = try await botCreateCandidate(args)
                try botCheck(candidate.bot, definitions: definitions, schedule: args.settings.schedule)
                let currentModel: String?
                if candidate.bot.modelPinned == true { currentModel = nil }
                else { currentModel = try await ProviderRouter(dataRoot: dataRoot).modelForSurface().model }
                let created: BotDefinition
                progress.writeStarted = true
                do { created = try definitions.create(candidate.bot) }
                catch let error as ToolFailureError { throw botTimingError(error, schedule: args.settings.schedule) }
                return try botDefinitionJSON(created,
                    details: args.details ?? false, operation: "created",
                    currentModel: currentModel,
                    notes: candidate.notes)
            case .update(let args):
                recordBotCadenceShim(args.settings)
                let candidate = try await botUpdateCandidate(args, definitions: definitions)
                do { try botCheck(candidate.bot, definitions: definitions, schedule: args.settings.schedule) }
                catch let error as ToolFailureError { throw botFieldsError(error) }
                let notebook = try botNotebookEdit(args.settings, turn: turn, surface: surface)
                let currentModel: String?
                if candidate.bot.modelPinned == true { currentModel = nil }
                else { currentModel = try await ProviderRouter(dataRoot: dataRoot).modelForSurface().model }
                var updated = candidate.bot
                progress.writeStarted = true
                if args.settings.editsDefinition {
                    do { updated = try definitions.update(candidate.bot, notebook: notebook) }
                    catch let error as ToolFailureError {
                        throw botFieldsError(botTimingError(error, schedule: args.settings.schedule))
                    }
                } else if let notebook { updated = try definitions.notebook(updated.id, notebook) }
                return try botDefinitionJSON(updated,
                    details: args.details ?? false, operation: "updated",
                    currentModel: currentModel,
                    notes: candidate.notes)
            case .learn(let args):
                return try standingBotLearn(turn: turn, surface: surface, args: args, definitions: definitions, progress: progress)
            case .delete(let args):
                let id = try botReference(args.id, definitions: definitions, dataRoot: dataRoot)
                if try definitions.get(id).deleted == true {
                    return .object(["status": .string("deleted"), "effects": .string("none"),
                                    "detail": .string("It was already deleted; nothing changed.")])
                }
                progress.writeStarted = true
                try definitions.delete(id)
                return .object(["status": .string("deleted"), "detail": .string("The session and saved replies are kept.")])
            case .pause(let args):
                let paused = args.paused
                let details = args.details ?? false
                let bot = try definitions.get(botReference(args.id, definitions: definitions, dataRoot: dataRoot))
                guard !bot.scheduleEnded else {
                    throw botArgumentError("This helper's automatic runs have ended.", field: "id",
                        accepted: "Use bot.update fields.until to extend the assignment. Direct messages and Run once remain available.")
                }
                guard bot.canPause else {
                    throw botArgumentError("This helper has no schedule to pause or resume. Manual messages and Run once remain available.",
                        field: "id", accepted: "The id of a scheduled helper from bot.list.")
                }
                let currentModel: String?
                if bot.modelPinned == true { currentModel = nil }
                else { currentModel = try await ProviderRouter(dataRoot: dataRoot).modelForSurface().model }
                progress.writeStarted = true
                return try botDefinitionJSON(definitions.pause(bot.id, paused: paused),
                    details: details, operation: paused ? "paused" : "resumed",
                    currentModel: currentModel)
            case .list(let args):
                return try await standingBotList(args: args, turn: turn, definitions: definitions, shelf: shelf)
            case .runOnce(let args):
                let bot = try definitions.get(botReference(args.id, definitions: definitions, dataRoot: dataRoot))
                let question = try args.question.map { try botString($0, field: "question") }
                guard let standingBotRunEnqueue else {
                    return .object(["status": .string("failed"), "reason": .string("run_queue_unavailable"),
                                    "effects": .string("none"),
                                    "detail": .string("The bot run queue is not connected.")])
                }
                progress.writeStarted = true
                let receipt = try standingBotRunEnqueue(bot.id, question, turn, invocation.botAncestry)
                let request = receipt.runID.uuidString
                return .object(["status": .string(receipt.accepted ? "queued" : "joined"), "id": .string(bot.id.uuidString),
                    "requestId": .string(request),
                    "read_with": .object(["action": .string("bot.reply"), "args": .object([
                        "id": .string(request), "bot_id": .string(bot.id.uuidString)])]),
                    "detail": .string("\(receipt.accepted ? "Queued" : "Joined") run \(request). Its result will be saved on the helper's shelf.")])
            case .shelfEntry(let args):
                return try await standingBotShelfEntry(turn: turn, invocation: invocation, args: args, definitions: definitions, shelf: shelf,
                    surface: surface, progress: progress)
            case .shelfRead(let args):
                if let read = try await standingBotContactRead(turn: turn, invocation: invocation, args: args, definitions: definitions) {
                    return read
                }
                return try standingBotShelfRead(turn: turn, args: args, definitions: definitions, shelf: shelf, progress: progress)
            }
        } catch let error as BotRunAdmissionError {
            return .object(["status": .string("unavailable"), "reason": .string(error.rawValue),
                "effects": .string(progress.writeStarted ? "unknown" : "none"), "detail": .string(error == .paused
                ? "This bot is paused; resume it to run it."
                : "This bot is already running; its result lands on the shelf when it finishes.")])
        } catch let error as BotChatContract.FollowingSettingsRefusal {
            return botFollowingRefusal(error, tool: tool, code: "bots_tool_failed")
        } catch let error as ToolFailureError {
            var result = ChatToolOutcome.failure(error: error, tool: tool)
            if case .object(var fields) = result {
                let code = error.code ?? "bots_tool_failed"
                fields["reason"] = .string(code)
                fields["failure_code"] = .string(code)
                fields["detail"] = .string(ChatToolOutcome.errorMessage(error))
                if !progress.writeStarted { fields["effects"] = .string("none") }
                result = .object(fields)
            }
            return result
        } catch let error as StandingBotsError {
            let refusal: Bool
            switch error {
            case .notFound, .alreadyExists, .staleDefinition, .invalidValue, .invalidCursor:
                refusal = !progress.writeStarted || ["bot_create", "bot_update", "bot_learn", "bot_pause", "bot_delete", "bot_run_once"].contains(tool)
            case .corruptStore: refusal = !progress.writeStarted
            }
            return .object(["status": .string("failed"), "reason": .string("bots_tool_failed"),
                            "effects": .string(refusal ? "none" : "unknown"),
                            "detail": .string(ChatToolOutcome.errorMessage(error))])
        } catch {
            return .object(["status": .string("failed"), "reason": .string("bots_tool_failed"),
                            "effects": .string(progress.writeStarted ? "unknown" : "none"),
                            "detail": .string(ChatToolOutcome.errorMessage(error))])
        }
    }

    private func standingBotList(args: BotListArgs, turn: Turn, definitions: BotDefinitionStore, shelf: ShelfStore) async throws -> JSONValue {
        let details = args.details ?? false
        let includeModels = args.includeModels ?? false
        let selected = try args.id.map { try definitions.get(botReference($0, definitions: definitions, dataRoot: dataRoot)) }
        let currentModel = try await ProviderRouter(dataRoot: dataRoot).modelForSurface().model
        let byBot = try shelf.entriesByBot()
        let iso = ISO8601DateFormatter()
        var result: [String: JSONValue] = ["status": .string("ok"), "bots": .array(try (selected.map { [$0] } ?? definitions.list()).map { bot in
            guard case .object(var row) = try botDefinitionJSON(bot, details: details, currentModel: currentModel) else {
                throw StandingBotsError.invalidValue("bot")
            }
            var lastCheck: ShelfEntry?
            var lastReply: Date?
            var total = 0, completed = 0, partial = 0
            for entry in byBot[bot.id] ?? [] {
                if entry.asked == true {
                    lastReply = max(lastReply ?? entry.runAt, entry.runAt)
                    continue
                }
                total += 1
                if entry.runtimeStatus == .completed { completed += 1 }
                if entry.completedWithIncompleteCoverage { partial += 1 }
                if lastCheck.map({ entry.runAt > $0.runAt }) ?? true { lastCheck = entry }
            }
            var checks: [String: JSONValue] = ["total": .int(Int64(total)), "completed": .int(Int64(completed))]
            if partial > 0 { checks["completedWithIncompleteCoverage"] = .int(Int64(partial)) }
            if let lastCheck {
                row["lastRunAt"] = .string(iso.string(from: lastCheck.runAt))
                checks["lastStatus"] = .string(lastCheck.runtimeStatus.rawValue)
                checks["lastHealth"] = .string(lastCheck.runHealth.rawValue)
                checks["lastCoverage"] = .string(lastCheck.coverageComplete.map { $0 ? "complete" : "partial" } ?? "unreported")
            }
            if let lastReply { row["lastReplyAt"] = .string(iso.string(from: lastReply)) }
            row["checks"] = .object(checks)
            if details, !turn.untrustedSteering, let notebook = bot.notebook { row["notebook"] = try botJSON(notebook) }
            return .object(row)
        })]
        if includeModels { result["model_choices"] = try await ProviderRouter(dataRoot: dataRoot).botModelChoices() }
        return .object(result)
    }
}

private func botDefinitionJSON(_ bot: BotDefinition, details: Bool = false, operation: String? = nil, currentModel: String? = nil,
    notes: [String] = []) throws -> JSONValue {
    guard case .object(var fields) = try botJSON(bot) else { throw StandingBotsError.invalidValue("bot") }
    if !details {
        let visible: Set<String> = ["id", "name", "personality", "brief", "provider", "model", "modelPinned", "reasoningEffort", "fast",
                                   "cadence", "automaticUntil", "paused", "budget", "eventTrigger", "notificationCondition", "briefAgentWhen"]
        fields = fields.filter { visible.contains($0.key) }
    }
    fields["status"] = .string("ok")
    if !notes.isEmpty { fields["notes"] = .array(notes.map(JSONValue.string)) }
    fields["model_selection"] = .string(bot.modelSelection(currentModel: currentModel))
    fields["session_id"] = .string(bot.sessionID)
    fields["daily_token_ceiling"] = bot.dailyTokenCeiling.map { .int(Int64($0)) } ?? .string("none")
    fields["schedule"] = .string(StandingBotSchedule.describe(bot.cadence))
    if case .cron = bot.cadence {
        fields["mac_timezone"] = .string(TimeZone.current.identifier)
        fields["timezone_detail"] = .string("Follows the Mac: \(TimeZone.current.identifier).")
    }
    let active = bot.eventTrigger != nil ? "on_event" : bot.cadence == .manual ? "manual" : "scheduled"
    fields["scheduler_status"] = .string(bot.scheduleEnded ? "ended" : bot.paused ? "paused" : active)
    let reference = JSONValue.string(bot.name)
    var actions: [String: JSONValue] = [
        "talk": .object(["tool": .string("agent_message"),
            "input": .object(["agent": reference, "text": .string("<your message>")])]),
        "open_reply": .object(["tool": .string("agent_read"), "input": .object(["agent": reference])]),
        "run_once": .object(["tool": .string("bot_run_once"), "input": .object(["id": reference])]),
    ]
    if bot.canPause {
        actions[bot.paused ? "resume" : "pause"] = .object(["tool": .string("bot_pause"),
            "input": .object(["id": reference, "paused": .bool(!bot.paused)])])
    }
    fields["actions"] = .object(actions.mapValues(ToolNameAliases.appPointer))
    if let operation {
        fields["operation"] = .string(operation)
        switch operation {
        case "created" where !bot.hasAutomaticWork:
            fields["detail"] = .string("Saved on demand. Send a message or run once whenever needed.")
        case "created" where bot.paused:
            fields["operation"] = .string("created")
            fields["detail"] = .string("""
                Saved paused; this call did not run the helper. Scheduled turns stay paused until resumed with bot_pause paused false. Manual \
                messages and run once remain available.
                """)
        case "created":
            fields["detail"] = .string(
                "Saved; this call did not run the helper. Send a message or run once when ready. Scheduled turns follow the saved timing.")
        case "updated" where bot.scheduleEnded:
            fields["detail"] = .string("Saved. Automatic runs ended. Set fields.until to extend them. Direct messages and Run once still work.")
        case "paused":
            fields["detail"] = .string("""
                Scheduled turns are paused. Any in-flight run is not cancelled. Manual messages and run once remain available; context and saved \
                replies are preserved.
                """)
        case "resumed":
            fields["detail"] = .string(bot.cadence == .manual
                ? "Unpaused with the same context and saved replies. Timing is manual, so no scheduled run was started."
                : "Scheduled turns are enabled with the same context and saved replies. This call did not start a run.")
        default:
            fields["detail"] = .string("Settings saved. The existing session and saved replies are preserved; this call did not start a run.")
        }
    }
    fields.removeValue(forKey: "sources")
    fields.removeValue(forKey: "notebook")
    return .object(fields)
}

final class BotCallProgress {
    var writeStarted = false
}
