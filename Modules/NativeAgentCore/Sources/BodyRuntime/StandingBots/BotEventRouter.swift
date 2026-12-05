import Foundation
import SenseCore
import PersistenceCore
// Blueprint: | `BotEventRouter.swift` | Accepted Slack events routed into eligible standing helper runs. |

public struct BotEventRouter: Sendable {
    private let dataRoot: URL
    private let isAutonomyEnabled: @Sendable () async -> Bool

    public init(dataRoot: URL, isAutonomyEnabled: @escaping @Sendable () async -> Bool = { true }) {
        self.dataRoot = dataRoot.standardizedFileURL
        self.isAutonomyEnabled = isAutonomyEnabled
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
            guard !bot.paused, let trigger = bot.eventTrigger else { return false }
            return trigger.wants(event)
        }
        guard !matched.isEmpty else { return [] }
        let store = BotEventStore(dataRoot: dataRoot)
        let queue = BotRunQueue(dataRoot: dataRoot)
        // Event waking spends unattended provider work and must honor its master switch.
        let allowed = await isAutonomyEnabled()
        var woken: [UUID] = []
        for bot in matched {
            guard allowed else {
                try store.record(BotEventRecord(source: event.source, target: event.target,
                    summary: event.summary, outcome: .held,
                    detail: "Autonomy is off"), bot: bot.id)
                continue
            }
            let context = Self.context(event)
            let receipt: BotRunReceipt
            do {
                receipt = try queue.enqueue(bot: bot.id, context: context, origin: .event,
                                            provenance: event.provenance, steeringSources: [], scope: scope)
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
            do {
                try store.record(BotEventRecord(source: event.source, target: event.target,
                    summary: event.summary, outcome: receipt.accepted ? .queued : .notRun,
                    detail: receipt.accepted ? nil : receipt.reason, requestID: receipt.accepted ? receipt.runID : nil), bot: bot.id)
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
