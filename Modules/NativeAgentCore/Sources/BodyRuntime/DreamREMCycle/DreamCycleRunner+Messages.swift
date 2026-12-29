import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import Synchronization
// Blueprint: | `DreamCycleRunner+Messages.swift` | Hold the night's ordered exchanges through every pass and take whole groups within the dream budget. Only a published revision leaves the reading |

extension DreamCycleRunner {
    private static let convCharBudget = 160_000
    private static let convCountLimit = 600

    final class NightMessages: Sendable {
        private typealias Snapshot = (reading: ChatHistoryIndex.NightReading, read: [String: String])
        private let snapshot = Mutex<Snapshot?>(nil)

        func exchanges(root: URL, since: Double, through: Date, read: [String: String]) throws -> ChatHistoryIndex.NightReading {
            try snapshot.withLock { held in
                if let held {
                    var next = held.reading
                    next.exchanges.removeAll { read[$0.source] != held.read[$0.source] }
                    return next
                }
                let all = try ChatHistoryIndex.shared(dataRoot: root).night(since: since, through: through, read: read)
                held = (all, read)
                return all
            }
        }
    }

    struct Reading {
        var messages: [(sessionId: String, role: String, content: String, source: String?)] = []
        var newest: Date?
        var sources: [DreamSourceRef] = []
        var material: [String: CognitiveReflectionCause] = [:]
        var revisions: [String: String] = [:]
        var remaining = 0
        var gaps: [String] = []
    }

    func gather(_ night: NightMessages, since: Double, through: Date) async throws -> Reading {
        let read = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).dreamExchanges()
        let reading = try night.exchanges(root: dataRoot, since: since, through: through, read: read)
        var page = Reading(gaps: reading.gaps)
        let exchanges = reading.exchanges.filter { exchange in
            guard exchange.messages.count > Self.convCountLimit else { return true }
            page.gaps.append("Exchange \(exchange.source) exceeds the night’s message budget and remains unread.")
            return false
        }
        var available = Self.convCharBudget
        for (index, exchange) in exchanges.enumerated() {
            try Task.checkCancellation()
            let rows = exchange.messages
            let overhead = rows.reduce(0) { $0 + $1.role.count + exchange.address.count + 4 }
            let length = rows.reduce(overhead) { $0 + $1.content.count }
            if !page.messages.isEmpty, page.messages.count + rows.count > Self.convCountLimit || length > available {
                page.remaining = exchanges[index...].reduce(0) { $0 + $1.messages.count }
                break
            }
            available -= overhead
            var left = rows.count
            for row in rows {
                let redacted = DreamPart.redact(row.content)
                let share = length > Self.convCharBudget ? available / left : available - left + 1
                let content = String(redacted.suffix(share))
                available -= content.count
                left -= 1
                let source = DreamSourceRef(kind: row.run == nil ? "message" : "exchange", id: row.run ?? row.id, sessionID: exchange.room,
                    livedDate: DreamREMSchedule.todayKey(now: row.at), messageID: row.run == nil ? nil : row.id)
                let reference = source.reference
                let safe = DreamPart.redact(reference) == reference
                let role = exchange.address + row.role
                page.messages.append((exchange.room, role, content, safe ? reference : nil))
                if safe {
                    page.sources.append(source)
                    page.material[reference] = CognitiveReflectionCause(text: "\(role):\n\(content)", sourcePeerIds: [])
                }
            }
            page.newest = exchange.at
            page.revisions[exchange.source] = exchange.revision
        }
        return page
    }
}
