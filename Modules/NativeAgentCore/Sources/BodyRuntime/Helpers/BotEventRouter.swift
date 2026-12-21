import Foundation
import SenseCore
import PersistenceCore
// Blueprint: | `BotEventRouter.swift` | Accepted Slack events routed into eligible standing helper runs; an event held by a waiting run is recorded queued under that run |

public struct BotEventRouter: Sendable {
    private let dataRoot: URL
    private let unattendedRefusal: @Sendable () async -> JSONValue?

    public init(dataRoot: URL, unattendedRefusal: @escaping @Sendable () async -> JSONValue? = { nil }) {
        self.dataRoot = dataRoot.standardizedFileURL
        self.unattendedRefusal = unattendedRefusal
    }

    @discardableResult
    public func deliver(_ event: BotIncomingEvent, scope: BotRunScope) async throws -> [UUID] {
        do { return try await deliverChecked(event, scope: scope) }
        catch {
            RepairOwed.owe(dataRoot, id: "bot-event-admission:" + event.id, kind: .run,
                evidence: [.init(source: "slack/inbound_delivery_journal.json", id: event.id)],
                operation: "bots.event.admission:" + event.id,
                owner: "bots/definitions, run-queue.json and last-events.json",
                words: """
                    Helper event \(event.id) from \(event.source.label) in \(event.target) was not fully recorded: \(error). Its accepted \
                    input remains in slack/inbound_delivery_journal.json. Inspect accepted run-queue requests before repairing the wake \
                    record; do not admit the event again to replace missing evidence.
                    """,
                lever: "Repair the named helper storage and reconcile its retained queue receipt.")
            throw error
        }
    }

    private func deliverChecked(_ event: BotIncomingEvent, scope: BotRunScope) async throws -> [UUID] {
        let definitions = try BotDefinitionStore(dataRoot: dataRoot).list()
        let matched = definitions.filter { bot in
            guard bot.automaticHold == nil, let trigger = bot.eventTrigger else { return false }
            return trigger.wants(event)
        }
        guard !matched.isEmpty else { return [] }
        let store = BotEventStore(dataRoot: dataRoot)
        let queue = BotRunQueue(dataRoot: dataRoot)
        let refusal = await unattendedRefusal()
        var woken: [UUID] = []
        for bot in matched {
            if let refusal {
                try store.record(BotEventRecord(source: event.source, target: event.target,
                    summary: event.summary, outcome: .held,
                    detail: refusal.objectValue?["detail"]?.stringValue), bot: bot.id)
                continue
            }
            let context = Self.context(event)
            let receipt: BotRunReceipt
            do {
                receipt = try queue.enqueue(bot: bot.id, context: context, origin: .event,
                                            provenance: event.provenance, eventID: event.id, steeringSources: [], scope: scope)
            } catch {
                let admissionError = error
                do {
                    try store.record(BotEventRecord(source: event.source, target: event.target,
                        summary: event.summary, outcome: .notRun,
                        detail: "Helper admission failed: \(admissionError)"), bot: bot.id)
                } catch {
                    throw StandingBotsError.corruptStore("""
                        Helper admission failed for \(bot.id): \(admissionError). Its wake record also failed: \(error). Inspect the queue and \
                        repair the named storage before reconciling this event.
                        """)
                }
                throw admissionError
            }
            let held = receipt.accepted || receipt.joined
            do {
                try store.record(BotEventRecord(source: event.source, target: event.target,
                    summary: event.summary, outcome: held ? .queued : .notRun,
                    detail: receipt.accepted ? nil : receipt.joined ? "Held for the run already waiting, with the events before it." : receipt.reason,
                    requestID: held ? receipt.runID : nil), bot: bot.id)
            } catch {
                throw StandingBotsError.corruptStore("""
                    Helper wake record unavailable for \(bot.id), request \(receipt.runID): \(error). The queue retains any accepted \
                    request; repair last-events.json without repeating admission.
                    """)
            }
            if receipt.accepted { woken.append(bot.id) }
        }
        return woken
    }

    static func context(_ event: BotIncomingEvent) -> String {
        "\(event.source.label) · \(event.target)\n\(event.summary)\nFrom \(event.verifiedUserID) in \(event.target):\n\(event.text)"
    }
}
