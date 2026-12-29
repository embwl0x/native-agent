import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ClockWork.swift` | Settle dream and REM cycles and deliver their matters |

public struct ClockWork: Sendable {
    let root: URL
    let attentionRouter: @Sendable () -> AttentionRouter

    public init(root: URL, attentionRouter: @escaping @Sendable () -> AttentionRouter) {
        self.root = root
        self.attentionRouter = attentionRouter
    }


    func surfaceDreamResult(_ report: DreamReport, date: String) async throws -> JSONValue {
        let stopped = report.stopped
        let errors = stopped ? [] : report.errors
        guard !report.disabled, report.skipReason != "already_running",
              report.entriesWritten > 0 || !errors.isEmpty else { return .object([:]) }
        let sections = report.sections.reversed()
        let failedWithoutEntry = sections.isEmpty && !errors.isEmpty
        let dateKey = sections.first?.date ?? date
        let agentName = NotificationDefaults.agentDisplayName(dataRoot: root)
        let title = failedWithoutEntry ? "\(agentName)'s dream didn't finish" : "\(agentName) dreamed"
        let message = Self.dreamInboxMessage(errors: errors, entries: sections.compactMap(\.snippet), published: !sections.isEmpty)
            + (stopped ? "\n\nI was stopped before I had finished telling you about it." : "")
        let itemId = "dream-cycle-\(dateKey)-\(UUID().uuidString.lowercased())"
        let delivery = try await tell(Matter(id: itemId, form: failedWithoutEntry ? .wentWrong : .done,
            from: "dream_cycle", title: title, summary: String((failedWithoutEntry ? "My dream stopped before I could write it down." : message).prefix(500)), words: message,
            symbol: "moon.stars.fill", open: sections.isEmpty ? nil : "page:dreams/" + dateKey))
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
        let message = Self.remInboxMessage(proposalsGenerated: completion.proposals, archivedEntries: completion.archivedEntries,
            tombstoneSkips: Self.anyInt(response["tombstoneSkips"]), growthMDEvicted: Self.anyBool(response["growthMDEvicted"]))
        let itemId = "rem-cycle-\(DreamREMSchedule.todayKey())-\(UUID().uuidString.lowercased())"
        let delivery = try await tell(Matter(id: itemId, form: .done, from: "rem_cycle", title: completion.proposals == 1 ? "I found a lesson in my dreams" : "I found \(completion.proposals) lessons in my dreams",
            summary: String(message.prefix(500)), words: message, symbol: "sparkles",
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
            words: NativeAppSecretRedactor.redactText(matter.words), symbol: matter.symbol,
            badge: matter.badge, open: matter.open, choices: matter.choices, evidence: matter.evidence, artifacts: matter.artifacts)
        let outcome = try await attentionRouter().tell(face, reach: .person(from: nil), turn: nil)
        var delivered: [JSONValue] = [], errors: [JSONValue] = [], pending: [JSONValue] = []
        for (door, verdict) in outcome.destinationOutcomes.sorted(by: { $0.key < $1.key }) {
            switch verdict {
            case .delivered: delivered.append(.string(door))
            case .deferred: pending.append(.string(door + ": deferred"))
            case .waiting: pending.append(.string(door + ": goes if they leave without knowing it"))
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
