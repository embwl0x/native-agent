import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ClockWork.swift` | Settle dream and REM cycles and deliver their matters |

public struct ClockWork: Sendable {
    struct DreamDiarySnippet: Sendable {
        let path: String
        let title: String
        let summary: String
    }

    let root: URL
    let attentionRouter: @Sendable () -> AttentionRouter

    public init(root: URL, attentionRouter: @escaping @Sendable () -> AttentionRouter) {
        self.root = root
        self.attentionRouter = attentionRouter
    }


    public func surfaceDreamResult(_ output: JSONValue) async throws -> JSONValue {
        let row = try JSONRow(output)
        guard let entries = try row.optionalInt("entriesWritten"), let sessions = try row.optionalInt("sessionsProcessed"),
              let disabled = try row.optionalBool("disabled") else { throw JSONRow.Malformed.field("dream result") }
        var errors = try row.strings("errors")
        let stopped = try row.optionalString("status") == "stopped"
        if stopped { errors = [] }
        guard !disabled, try row.optionalString("skipReason") != "already_running",
              entries > 0 || !errors.isEmpty else { return .object([:]) }
        let failedWithoutEntry = entries <= 0 && !errors.isEmpty
        guard let dateKey = try row.optionalString("entryDate") else {
            throw PersistenceCoreError.ioFailure("The dream result has no entry date; its presentation remains owed.")
        }
        let entriesForToday: [DreamDiarySnippet]
        do { entriesForToday = try Self.dreamEntriesForToday(dataRoot: root, dateKey: dateKey, written: entries) }
        catch {
            // The cycle already ran. Keep its result and name the separate presentation failure; never rerun a dream to reconstruct a card.
            entriesForToday = []
            errors.append("The dream result is retained, but its diary presentation is unavailable: \(error.localizedDescription)")
        }
        let paths = entriesForToday.map { $0.path }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let agentName = NativeAgentNotificationDefaults.agentDisplayName(dataRoot: root)
        let title = failedWithoutEntry ? "\(agentName) dream needs repair" : "\(agentName) dreamed"
        let message = Self.dreamInboxMessage(entriesWritten: entries, sessionsProcessed: sessions, errors: errors, entries: entriesForToday)
            + (stopped ? "\n\nDream delivery remains pending after Stop." : "")
        let itemId = "dream-cycle-\(dateKey)-\(UUID().uuidString.lowercased())"
        let delivery = try await tell(Matter(id: itemId, form: failedWithoutEntry ? .wentWrong : .done,
            from: "dream_cycle", title: title, summary: String(message.prefix(500)), words: message,
            symbol: "moon.stars.fill", badge: "DREAM", artifacts: paths.map { .init(source: Matter.files, id: $0) }))
        var receipt: [String: JSONValue] = [
            "inboxItemId": .string(itemId), "delivery": delivery
        ]
        let (archived, archiveFailure) = await archiveOlderDreamInboxItems(keeping: itemId)
        receipt["archivedOlderDreamInboxItems"] = .int(Int64(archived))
        if let archiveFailure { receipt["archiveFailure"] = .string(archiveFailure) }
        if failedWithoutEntry { receipt["failureKind"] = .string("dream_failed_before_write") }
        return .object(receipt)
    }


    public func surfaceREMResult(_ response: [String: Any]) async throws -> JSONValue {
        let output: JSONValue = .object(try NativeActionWire.jsonValueBody(response))
        guard let rawOutcome = response["outcome"] as? String, let outcome = REMRunReportPayload.Outcome(rawValue: rawOutcome) else {
            throw PersistenceCoreError.ioFailure("REM returned no typed outcome; completion is unavailable.")
        }
        if outcome == .skipped {
            guard let reason = response["skipReason"] as? String, !reason.isEmpty else {
                throw PersistenceCoreError.ioFailure("REM skipped without its reason; completion is unavailable.")
            }
            return output
        }
        guard outcome == .completed else { throw PersistenceCoreError.ioFailure("REM did not complete: \(rawOutcome)") }
        let completion = try REMRunReportPayload.validatedManualCompletion(response: response).get()
        guard completion.proposals > 0 else { return output }
        let agentName = NativeAgentNotificationDefaults.agentDisplayName(dataRoot: root)
        let message = Self.remInboxMessage(proposalsGenerated: completion.proposals, archivedEntries: completion.archivedEntries,
            tombstoneSkips: Self.anyInt(response["tombstoneSkips"]), growthMDEvicted: Self.anyBool(response["growthMDEvicted"]))
        let itemId = "rem-cycle-\(DreamREMSchedule.todayKey())-\(UUID().uuidString.lowercased())"
        let delivery = try await tell(Matter(id: itemId, form: .done, from: "rem_cycle", title: "\(agentName) REM cycle",
            summary: String(message.prefix(500)), words: message, symbol: "sparkles", badge: "REM",
            artifacts: Self.remRelatedPaths(dataRoot: root).map { .init(source: Matter.files, id: $0) }))
        var receipt = output.objectValue ?? [:]
        receipt["inboxItemId"] = .string(itemId)
        receipt["delivery"] = delivery
        return .object(receipt)
    }


    @discardableResult
    func tell(_ matter: Matter) async throws -> JSONValue {
        let face = Matter(id: matter.id, form: matter.form, from: matter.from,
            title: NativeAppSecretRedactor.redactText(String(matter.title.prefix(160))),
            summary: NativeAppSecretRedactor.redactText(String(matter.summary.prefix(500))),
            words: NativeAppSecretRedactor.redactText(String(matter.words.prefix(2000))), symbol: matter.symbol,
            badge: matter.badge, open: matter.open, choices: matter.choices, evidence: matter.evidence, artifacts: matter.artifacts)
        let outcome = try await attentionRouter().tell(face, reach: .person(from: nil), turn: nil)
        var delivered: [JSONValue] = [], errors: [JSONValue] = [], pending: [JSONValue] = []
        for (door, verdict) in outcome.destinationOutcomes.sorted(by: { $0.key < $1.key }) {
            switch verdict {
            case .delivered: delivered.append(.string(door))
            case .deferred: pending.append(.string(door + ": deferred"))
            case .notDelivered(let reason): errors.append(.string(door + ": " + reason))
            case .unknown(_, let reason): pending.append(.string(door + ": " + reason))
            case .suppressed(let preference): pending.append(.string(door + ": suppressed by " + preference))
            }
        }
        var fields: [String: JSONValue] = ["delivered": .array(delivered), "errors": .array(errors),
                                         "not_delivered": .array(pending), "destinations": .object(outcome.destinationFields)]
        if let held = outcome.deferredFields { fields.merge(held.filter { $0.key != "delivered" }) { _, new in new } }
        return .object(fields)
    }

    func archiveOlderDreamInboxItems(keeping keepItemId: String) async -> (Int, String?) {
        let forPerson = ForPerson.at(root)
        var count = 0
        do {
            for old in try await forPerson.matters() where old.face?.from == "dream_cycle" && old.id != keepItemId
                && (ForPerson.reading(old) == .unread || ForPerson.reading(old) == .read) {
                try await forPerson.putAway(old.id, .resolved)
                count += 1
            }
        } catch {
            return (count, error.localizedDescription)
        }
        return (count, nil)
    }
}
