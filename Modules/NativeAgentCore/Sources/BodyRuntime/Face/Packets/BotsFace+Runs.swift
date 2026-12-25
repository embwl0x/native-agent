import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `BotsFace+Runs.swift` | A helper's latest runs, each opening what that run said and could not cover, and labelled when it ran under an earlier brief |

extension BotsFace {
    static func isRun(_ item: String) -> Bool { DocumentSubject.helperRun(item) != nil }

    static func runs(_ record: BotsShelfRecord) -> [PartFace.Section] {
        let bot = record.definition, id = bot.id.uuidString
        let runs = record.sortedEntries.prefix(5).map { runRow($0, brief: bot.briefVersion) }
        guard !runs.isEmpty else { return [] }
        return [.init(id: id + "/runs", title: bot.name + " · Latest runs", style: .timeline, rows: runs)]
    }

    static func runRow(_ entry: ShelfEntry, brief: Int?) -> PartFace.Row {
        let incomplete = entry.completedWithIncompleteCoverage
        var words: [String] = []
        if let brief, brief != entry.briefVersion { words.append("For an earlier brief.") }
        if entry.asked == true { words.append("In reply to a message.") }
        words += entry.runDetails
        if let reason = entry.coverageReason, !words.contains(reason) { words.append(reason) }
        return .init(id: entry.id.uuidString, title: NativeAppSecretRedactor.redactText(headline(entry)),
            detail: words.isEmpty ? nil : NativeAppSecretRedactor.redactText(words.joined(separator: "\n")),
            value: incomplete ? BotsShelfRecord.health(entry.runHealth) : runWord(entry.runtimeStatus),
            at: NativeTimestampFormat.plainZulu(entry.runAt), tone: incomplete ? .quiet : runTone(entry.runtimeStatus),
            open: "page:bots/" + DocumentSubject.helperRunItem(entry.id.uuidString))
    }

    @concurrent static func run(_ item: String, engine: NativeAgentEngine) async throws -> (face: PartFace, sources: [String: [String]]) {
        guard let raw = DocumentSubject.helperRun(item) else {
            throw PartCallError(code: "helper_run_invalid", message: "Choose a run from Helpers.")
        }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2, let last = parts.last, let id = UUID(uuidString: String(last)) else {
            throw PartCallError(code: "helper_run_invalid", message: "Choose a run from Helpers.")
        }
        let entry = try ShelfStore(dataRoot: engine.dataRoot).entry(id)
        if parts.count == 2, UUID(uuidString: String(parts[0])) != entry.botId {
            throw PartCallError(code: "helper_run_mismatch", message: "This reply belongs to another helper.")
        }
        let (brief, chat) = await MainActor.run { () -> (Int?, PartFace.Row?) in
            let owner = engine.contactThreads, index = engine.transcripts
            let helper = owner.helpers.first { $0.id == entry.botId }
            let brief = owner.helpersRefreshError == nil ? helper?.definition.briefVersion : nil
            guard let session = entry.sessionID, !session.isEmpty else { return (brief, nil) }
            if index.sessionIndexError != nil || !index.hasLoadedSessionIndex {
                return (brief, .init(id: "chat", title: "I can’t check the chat list right now."))
            }
            guard index.sessions.contains(where: { $0.id == session }) else { return (brief, nil) }
            return (brief, .init(id: "chat", title: "Open chat", open: "chat:" + session))
        }
        var row = runRow(entry, brief: brief)
        row.open = nil
        var rows = [row]
        if let chat { rows.append(chat) }
        var sections: [PartFace.Section] = [
            .init(id: "run", title: entry.runAt.formatted(date: .abbreviated, time: .standard), style: .list, rows: rows)
        ]
        if !entry.actualReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append(.init(id: "said", rows: [], block: .init(kind: "document", key: item,
                text: NativeAppSecretRedactor.redactText(entry.actualReply), format: "plain", copy: true)))
        }
        let sources = entry.sources ?? []
        return (PartFace(sections: sections), [row.id: sources, item: sources])
    }

    static func runWord(_ status: BotRunStatus) -> String {
        status == .completed ? "Done" : status.rawValue.prefix(1).uppercased() + status.rawValue.dropFirst()
    }

    private static func runTone(_ status: BotRunStatus) -> PartFace.Tone {
        switch status {
        case .completed: .done
        case .failed, .interrupted: .failed
        case .waitingForApproval, .waitingOnPerson: .attention
        case .stopped: .quiet
        }
    }

    private static func headline(_ entry: ShelfEntry) -> String {
        guard !entry.actualReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return entry.runtimeStatus == .completed && entry.runHealth == .nothingNew ? "Checked, nothing new" : "No reply saved"
        }
        let words = BotHeadline.make(from: entry.headline.isEmpty ? entry.actualReply : entry.headline)
        return words.isEmpty ? "Saved reply" : words
    }
}
