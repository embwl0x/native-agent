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
        let definitions = try BotDefinitionStore(dataRoot: dataRoot).list()
        let matched = definitions.filter { bot in
            guard bot.automaticHold == nil, let trigger = bot.eventTrigger else { return false }
            return trigger.wants(event)
        }
        guard !matched.isEmpty else { return [] }
        let store = BotEventStore(dataRoot: dataRoot)
        let queue = BotRunQueue(dataRoot: dataRoot)
        let refusal = await unattendedRefusal()
        let context = "\(event.source.label) message from \(event.verifiedUserID) in \(event.target):\n\(event.text)"
        let summary = event.summary
        var woken: [UUID] = []
        var failures: [String] = []
        for bot in matched {
            try Task.checkCancellation()
            var record = BotEventRecord(source: event.source, target: event.target, summary: summary, outcome: .held)
            if let refusal {
                record.detail = refusal.objectValue?["detail"]?.stringValue
            } else {
                do {
                    let receipt = try queue.enqueue(bot: bot.id, context: context, origin: .event,
                        provenance: event.provenance, eventID: event.id, steeringSources: [], scope: scope)
                    let held = receipt.accepted || receipt.joined
                    record.outcome = held ? .queued : .notRun
                    record.requestID = held ? receipt.runID : nil
                    record.detail = receipt.accepted ? nil : receipt.joined ? "Held for the run already waiting, with the events before it." : receipt.reason
                    if receipt.accepted { woken.append(bot.id) }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    record.outcome = .notRun
                    record.detail = "Helper admission failed: \(error)"
                    failures.append("Helper admission failed for \(bot.id): \(error)")
                }
            }
            do { try store.record(record, bot: bot.id) }
            catch {
                let request = record.requestID.map { ", request \($0)" } ?? ""
                failures.append("Helper wake record unavailable for \(bot.id)\(request): \(error). Repair last-events.json without repeating admission.")
            }
        }
        if !failures.isEmpty { throw StandingBotsError.corruptStore(failures.joined(separator: "\n")) }
        return woken
    }
}
