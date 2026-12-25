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
                return try botSaved(created, .created, details: args.details, currentModel: currentModel, notes: candidate.notes)
            case .update(let args):
                recordBotCadenceShim(args.settings)
                let candidate = try await botUpdateCandidate(args, definitions: definitions)
                do { try botCheck(candidate.bot, definitions: definitions, schedule: args.settings.schedule) }
                catch let error as ToolFailureError { throw botFieldsError(error) }
                let notebook = try botNotebookEdit(args.settings, turn: turn)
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
                return try botSaved(updated, .updated, details: args.details, currentModel: currentModel,
                                    notes: candidate.notes + [botNoteLong(args.settings.notebook)].compactMap { $0 })
            case .learn(let args):
                return try standingBotLearn(turn: turn, args: args, definitions: definitions, progress: progress)
            case .delete(let args):
                let bot = try botReference(args.id, definitions: definitions, dataRoot: dataRoot)
                if bot.deleted == true {
                    return try DetailAnswer(detail: "It was already deleted; nothing changed.").answer(status: "deleted", ["effects": .string("none")])
                }
                progress.writeStarted = true
                try definitions.delete(bot.id)
                return try DetailAnswer(detail: "The session and saved replies are kept.").answer(status: "deleted")
            case .pause(let args):
                let paused = args.paused
                let bot = try botReference(args.id, definitions: definitions, dataRoot: dataRoot)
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
                return try botSaved(definitions.pause(bot.id, paused: paused), paused ? .paused : .resumed, details: args.details,
                    currentModel: currentModel)
            case .list(let args):
                return try await standingBotList(args: args, turn: turn, definitions: definitions, shelf: shelf)
            case .runOnce(let args):
                let bot = try botReference(args.id, definitions: definitions, dataRoot: dataRoot)
                let question = try args.question.map { try botString($0, field: "question") }
                guard let standingBotRunEnqueue else {
                    return .object(["status": .string("failed"), "reason": .string("run_queue_unavailable"),
                                    "effects": .string("none"),
                                    "detail": .string("The bot run queue is not connected.")])
                }
                progress.writeStarted = true
                let receipt = try standingBotRunEnqueue(bot.id, question, turn, invocation.botAncestry)
                return try BotRun(run: receipt.runID, bot: bot.id).answer(status: receipt.accepted ? "queued" : "joined")
            case .shelfEntry(let args):
                return try await standingBotShelfEntry(turn: turn, invocation: invocation, args: args, definitions: definitions, shelf: shelf,
                    surface: surface, progress: progress)
            case .shelfRead(let args):
                let selected: BotDefinition?
                if let reference = args.id, let door = invocation.appDoor {
                    switch try botCorrespondent(reference, definitions: definitions, dataRoot: dataRoot, showChoices: true) {
                    case .helper(let bot): selected = bot
                    case .contact(let contact):
                        return try await standingBotContactRead(turn: turn, invocation: invocation, args: args,
                            door: door, contact: contact, reference: reference)
                    }
                } else {
                    selected = try args.id.map { try botReference($0, definitions: definitions, dataRoot: dataRoot, showChoices: true) }
                }
                return try standingBotShelfRead(turn: turn, args: args, selected: selected, definitions: definitions, shelf: shelf, progress: progress)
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
        let selected = try args.id.map { try botReference($0, definitions: definitions, dataRoot: dataRoot, showChoices: true) }
        let read = try selected == nil ? definitions.read() : nil
        let shown = selected.map { [$0] } ?? read?.definitions.filter { $0.deleted != true } ?? []
        let currentModel: String?
        if shown.contains(where: { $0.modelPinned != true }) {
            currentModel = try await ProviderRouter(dataRoot: dataRoot).modelForSurface().model
        } else { currentModel = nil }
        let byBot = try shown.isEmpty ? [:] : shelf.entriesByBot()
        let bots = shown.map { bot in
            var entry = BotEntry(bot, details: details, currentModel: currentModel)
            entry.stand(HelperStanding(byBot[bot.id] ?? [], assignment: bot.briefVersion))
            if details, !turn.untrustedSteering, let notebook = bot.notebook { entry.open(notebook) }
            return entry
        }
        let unread = read?.unread.map(\.uuidString).sorted() ?? []
        var choices: [BotModelChoice]?
        if args.includeModels == true {
            choices = try await ProviderRouter(dataRoot: dataRoot).botModelChoices().arrayValue?.compactMap { BotModelChoice($0) }
        }
        return try BotList(bots: bots, unreadable: unread.isEmpty ? nil : unread,
            unreadableNote: unread.isEmpty ? nil
                : "These helpers still stand; their saved definitions do not read, so they do not run until one is repaired.",
            modelChoices: choices).answer(status: "ok")
    }
}

private enum BotSaved { case created, updated, paused, resumed }

private func botSaved(_ bot: BotDefinition, _ change: BotSaved, details: Bool?, currentModel: String?, notes: [String] = []) throws -> JSONValue {
    let detail: String
    switch change {
    case .created where !bot.hasAutomaticWork:
        detail = "Saved on demand. Send a message or run once whenever needed."
    case .created where bot.paused:
        detail = """
            Saved paused; this call did not run the helper. Scheduled turns stay paused until resumed with bot.pause paused false. Manual \
            messages and run once remain available.
            """
    case .created:
        detail = "Saved; this call did not run the helper. Send a message or run once when ready. Scheduled turns follow the saved timing."
    case .updated where bot.scheduleEnded:
        detail = "Saved. Automatic runs ended. Set fields.until to extend them. Direct messages and Run once still work."
    case .updated:
        detail = "Settings saved. The existing session and saved replies are preserved; this call did not start a run."
    case .paused:
        detail = """
            Scheduled turns are paused. Any in-flight run is not cancelled. Manual messages and run once remain available; context and saved \
            replies are preserved.
            """
    case .resumed:
        detail = bot.cadence == .manual
            ? "Unpaused with the same context and saved replies. Timing is manual, so no scheduled run was started."
            : "Scheduled turns are enabled with the same context and saved replies. This call did not start a run."
    }
    return try BotEntry(bot, details: details ?? false, currentModel: currentModel, detail: detail, notes: notes).answer(status: "ok")
}

final class BotCallProgress {
    var writeStarted = false
}
