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
    /// The accepted request this event queued, so a later hold settles this event and no other.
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
    public init(dataRoot: URL) { disk = StandingBotsDisk(dataRoot: dataRoot) }
    private var path: URL { disk.root.appendingPathComponent("last-events.json") }

    private func records() throws -> [String: BotEventRecord] {
        try disk.read([String: BotEventRecord].self, at: path) ?? [:]
    }

    public func lastEvents() throws -> [UUID: BotEventRecord] {
        let saved = try disk.locked { try records() }
        return Dictionary(saved.compactMap { key, value in
            UUID(uuidString: key).map { ($0, value) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Update the held request's own evidence; a later event queued for the same bot keeps its label.
    func hold(bot id: UUID, request: UUID, detail: String) throws {
        try disk.locked {
            var saved = try records()
            guard var record = saved[id.uuidString], record.outcome == .queued, record.requestID == request else { return }
            record.outcome = .held
            record.detail = detail
            saved[id.uuidString] = record
            try disk.write(saved, at: path)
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
