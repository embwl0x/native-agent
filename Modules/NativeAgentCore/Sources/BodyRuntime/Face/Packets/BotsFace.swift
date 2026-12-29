import MacNerves
import SenseCore
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `BotsFace.swift` | Helper schedule and standing for the index, details and brief for the thread and phone; Run once and Paused call their owners |

enum BotsFace {
    static func isDocument(_ item: String) -> Bool {
        let parts = item.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let id = parts.first, parts.last == "brief" else { return false }
        return UUID(uuidString: String(id)) != nil
    }

    @MainActor static func body(_ engine: NativeAgentEngine) -> PartFaces.Body {
        { item in
            guard isDocument(item), let raw = item.split(separator: "/").first, let id = UUID(uuidString: String(raw)) else {
                throw PartCallError(code: "helper_document_invalid", message: "Choose a helper's brief document.")
            }
            let owner = engine.contactThreads
            if let failure = owner.helpersRefreshError { throw PartCallError(code: "helpers_unavailable", message: failure) }
            guard owner.helpersLoaded else {
                throw PartCallError(code: "helpers_unread", message: "The helper owner has not returned its definitions.")
            }
            guard let helper = owner.helpers.first(where: { $0.definition.id == id }) else {
                throw PartCallError(code: "helper_not_found", message: "This helper is absent from the owner's checked definitions.")
            }
            return (helper.definition.brief, String(helper.definition.updatedAt.timeIntervalSinceReferenceDate))
        }
    }

    @MainActor static func reader(_ engine: NativeAgentEngine) -> PartFaces.Read {
        engine.contactThreads.startHelpers(engine: engine)
        return { try await read(engine) }
    }

    @concurrent static func read(_ engine: NativeAgentEngine) async throws -> (face: PartFace, epoch: UInt64) {
        let epoch = UInt64(Date().timeIntervalSince1970 * 1000)
        let state = await MainActor.run {
            let owner = engine.contactThreads, transcripts = engine.transcripts
            return (problem: owner.helpersRefreshError, loaded: owner.helpersLoaded, unattended: owner.helpersUnattended,
                    records: owner.helpers, indexProblem: transcripts.sessionIndexError, indexLoaded: transcripts.hasLoadedSessionIndex,
                    sessions: transcripts.sessions, accounts: engine.providers.connections)
        }
        if let problem = state.problem {
            throw PartCallError(code: "helpers_unavailable", message: problem)
        }
        guard state.loaded, let unattended = state.unattended else {
            throw PartCallError(code: "helpers_unread", message: "Helpers are still being read. Their definitions and run history are kept.")
        }
        let records = state.records
        let indexProblem = state.indexProblem ?? (state.indexLoaded ? nil : "The conversation index is still being read.")
        let sessions = indexProblem == nil ? Set(state.sessions.map(\.id)) : []
        let models: [String: [String: String]] = Dictionary(state.accounts.map { account in
            (account.provider_id, Dictionary(account.models.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }))
        }, uniquingKeysWith: { first, _ in first })
        var sections: [PartFace.Section] = []
        for record in records {
            sections += helper(record, sessions: sessions, indexProblem: indexProblem, models: models)
        }
        let count = records.count
        var line = count == 0 ? "No helpers yet." : "\(count) \(count == 1 ? "helper" : "helpers")."
        let missed = records.filter { $0.missed != nil }.count
        if missed > 0 { line += " \(missed) \(missed == 1 ? "helper has" : "helpers have") a missed run." }
        var notes: [PartFace.Row] = []
        if !unattended { notes.append(.init(id: "unattended", title: BotsShelfUnattended.pageLine)) }
        notes.append(.init(id: "make-or-change", title: count == 0
            ? "Tell me what you want done and when, and I'll make a helper for it." : "To change a helper or make another, tell me."))
        sections.append(.init(id: "helpers-note", style: .note, rows: notes))
        return (.init(title: "Helpers", line: line, sections: sections), epoch)
    }

    private static func helper(_ record: BotsShelfRecord, sessions: Set<String>, indexProblem: String?,
                               models: [String: [String: String]]) -> [PartFace.Section] {
        let bot = record.definition, id = bot.id.uuidString
        let issue = record.modelChoiceIssue ?? bot.modelChoiceProblem
        let conversation = sessions.contains(bot.sessionID)
        var detail = [modelLine(bot, choice: record.choice, models: models)]
        if let issue { detail.append(issue + " Tell me in chat to change this helper.") }
        let standing = record.standing
        var summary = [timingLine(record.scheduleLine)]
        if bot.canPause && (bot.paused || record.needsModelChoice || !record.unattendedAllowed) {
            summary.insert(timingLine(record.cadence), at: 0)
        }
        if let issue = record.runReadIssue { summary.append(issue) }
        if let latest = standing.latest, latest.asked == true, latest.runtimeStatus != .completed {
            summary.append("Last message · " + runWord(latest.runtimeStatus))
        }
        if let line = standing.line { summary.append(line) }
        else if standing.newest == nil, record.runReadIssue == nil { summary.append("No runs yet.") }
        if !standing.missing.isEmpty { detail.append("Still missing: " + standing.missing.joined(separator: " · ")) }
        if let indexProblem { detail.append(indexProblem) }
        var rows: [PartFace.Row] = [
            .init(id: id, title: bot.name, detail: summary.joined(separator: "\n"), value: record.statusWord,
                at: record.running ? record.startedAt.map { NativeTimestampFormat.plainZulu($0) } : nil,
                symbol: bot.eventTrigger != nil ? "bolt" : bot.cadence == .manual ? "wrench.and.screwdriver" : "clock",
                tone: tone(record.status),
                open: issue == nil && conversation ? "chat:" + bot.sessionID : nil,
                actions: [.init(id: "bot.run_once", label: "Run once", role: .primary, call: PartFace.Call("bots.check", ["id": .string(id)]))]),
            .init(id: id + "/model", title: "Model", detail: detail.joined(separator: "\n"))
        ]
        if bot.canPause {
            rows.append(.init(id: id + "/paused", title: "Paused", detail: "Holds its scheduled and event runs; Run once still works.",
                control: .toggle(bot.paused, call: PartFace.Call("bots.paused", ["id": .string(id)]))))
        }
        if let wake = record.wakeLine { rows.append(.init(id: id + "/wake", title: "Wake", detail: wake)) }
        if let missed = record.missed {
            rows.append(.init(id: id + "/missed", title: "Missed run", detail: missed.words, at: NativeTimestampFormat.plainZulu(missed.dueAt), tone: .attention))
        }
        let sections: [PartFace.Section] = [
            .init(id: id, title: bot.name, style: .list, rows: rows),
            .init(id: id + "/brief", title: bot.name + " · Brief", style: .note,
                rows: [], block: .init(key: id + "/brief", revision: String(bot.updatedAt.timeIntervalSinceReferenceDate))),
        ]
        return sections + runs(record)
    }

    @MainActor static func check(_ engine: NativeAgentEngine, _ input: [String: JSONValue]) async throws -> HostVerbEffect {
        let id = try await helper(engine, input)
        return {
            do {
                let request = try await BotRunConversation.enqueueRequestedCheck(botID: id, dataRoot: engine.dataRoot)
                return "Run request: " + request.uuidString + ". Its reply stays in this helper's conversation."
            } catch { throw PartCallError(code: "helper_action_failed", message: ChatToolOutcome.errorMessage(error)) }
        }
    }

    @MainActor static func paused(_ engine: NativeAgentEngine, _ input: [String: JSONValue]) async throws -> HostVerbEffect {
        guard case .bool(let paused)? = input["value"] else {
            throw PartCallError(code: "paused_value", message: "Paused takes value true or false; nothing changed.")
        }
        let id = try await helper(engine, input)
        return {
            let store = BotDefinitionStore(dataRoot: engine.dataRoot)
            do { _ = try await Task.detached { try store.pause(id, paused: paused) }.value }
            catch { throw PartCallError(code: "helper_action_failed", message: ChatToolOutcome.errorMessage(error)) }
            return paused ? "Paused." : "Resumed."
        }
    }

    @MainActor private static func helper(_ engine: NativeAgentEngine, _ input: [String: JSONValue]) async throws -> UUID {
        guard let id = input["id"]?.stringValue.flatMap(UUID.init(uuidString:)) else {
            throw PartCallError(code: "helper_row", message: "id is a helper's id from Helpers; nothing changed.")
        }
        let store = BotDefinitionStore(dataRoot: engine.dataRoot)
        let bot: BotDefinition
        do { bot = try await Task.detached { try store.get(id) }.value }
        catch { throw PartCallError(code: "helper_action_failed", message: ChatToolOutcome.errorMessage(error)) }
        guard bot.deleted != true else {
            throw PartCallError(code: "helper_unavailable", message: "This helper was deleted. Read Helpers again; its saved replies are kept.")
        }
        return id
    }

    private static func modelLine(_ bot: BotDefinition, choice: ProviderTurnChoice?, models: [String: [String: String]]) -> String {
        let pinned = bot.modelPinned == true
        guard let model = choice?.model ?? (pinned ? bot.model : nil), !model.isEmpty else {
            return pinned ? "Its model can't be read." : "Uses the model set on Providers."
        }
        let name = (choice?.provider ?? bot.provider).flatMap { models[$0]?[model] } ?? model
        return "Uses " + name + (pinned ? "." : ", as set on Providers.")
    }

    private static func timingLine(_ schedule: String) -> String {
        let line = schedule.replacingOccurrences(of: " · Next ", with: ", next ")
            .replacingOccurrences(of: " · Not scheduled yet", with: ", not scheduled yet")
            .replacingOccurrences(of: " · ", with: ", ")
        return line == "Manual" ? "Runs when asked." : line.hasSuffix(".") ? line : line + "."
    }

    private static func tone(_ status: BotsShelfRecord.Status) -> PartFace.Tone {
        switch status {
        case .running: .live
        case .failed, .interrupted: .failed
        case .needsModelChoice, .waitingForApproval, .waitingOnPerson: .attention
        case .ready: .done
        case .queued, .new, .paused, .stopped, .partlyChecked: .quiet
        }
    }
}
