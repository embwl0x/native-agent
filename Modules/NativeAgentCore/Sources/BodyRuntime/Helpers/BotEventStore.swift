import Foundation
// Blueprint: | `BotEventStore.swift` | Durable last-events.json evidence and event retention. |

public enum BotEventOutcome: String, Codable, Sendable {
    case queued, held, notRun = "not_run"
}

public struct BotEventRecord: Codable, Equatable, Sendable {
    public var source: BotEventSource
    public var target: String
    public var summary: String
    public var at: Date
    public var outcome: BotEventOutcome
    public var detail: String?
    public var requestID: UUID?

    public init(source: BotEventSource, target: String, summary: String, at: Date = Date(),
                outcome: BotEventOutcome, detail: String? = nil, requestID: UUID? = nil) {
        self.source = source
        self.target = target
        self.summary = summary
        self.at = at
        self.outcome = outcome
        self.detail = detail
        self.requestID = requestID
    }
}

public struct BotEventStore: Sendable {
    private let disk: StandingBotsDisk
    private let queue: BotRunQueue
    public init(dataRoot: URL) {
        disk = StandingBotsDisk(dataRoot: dataRoot)
        queue = BotRunQueue(dataRoot: dataRoot)
    }
    private var path: URL { disk.root.appendingPathComponent("last-events.json") }

    private func records() throws -> [String: BotEventRecord] {
        try disk.read([String: BotEventRecord].self, at: path) ?? [:]
    }

    func lastEvents(for helperIDs: Set<UUID>) throws -> [UUID: (record: BotEventRecord, issue: String?)] {
        try disk.locked {
            try records().reduce(into: [UUID: (record: BotEventRecord, issue: String?)]()) { events, entry in
                guard let id = UUID(uuidString: entry.key), helperIDs.contains(id), events[id] == nil else { return }
                var record = entry.value
                var issue: String?
                if record.outcome == .queued, let requestID = record.requestID {
                    do {
                        if let refusal = try queue.refusalUnlocked(bot: id, requestID: requestID) {
                            record.outcome = refusal.held == true ? .held : .notRun
                            record.detail = refusal.detail
                        }
                    } catch {
                        issue = "Refusal evidence for request \(requestID) is unreadable (\(error))."
                    }
                }
                events[id] = (record, issue)
            }
        }
    }

    func record(_ record: BotEventRecord, bot id: UUID) throws {
        try disk.locked {
            var saved = try records()
            saved[id.uuidString] = record
            try disk.write(saved, at: path)
        }
    }
}
