import Foundation

// Blueprint: | `MobileDeskSnapshot.swift` | `DeskKind`, `DeskStatus`, `WorkOverview`: bounded Desk copies; no decision authority |

public enum DeskKind: String, Sendable, CaseIterable, Equatable {
    case watch, plan, project, gh, standing
}

public enum DeskStatus: String, Sendable, CaseIterable, Equatable {
    case watch, flag, now, next, todo, done, blocked, canceled

    public var isTerminal: Bool { self == .done || self == .canceled }
}

public extension DeskStatus {
    var displayLabel: String {
        switch self {
        case .now: "now"
        case .next: "next"
        case .blocked: "blocked"
        case .flag: "needs attention"
        case .done: "done"
        case .todo: "to do"
        case .watch: "watching"
        case .canceled: "cancelled"
        }
    }
}

public struct WorkOverviewReference: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case desk, approval, execution, inbox
    }
    public var kind: Kind
    public var id: String
    public init(kind: Kind, id: String) { self.kind = kind; self.id = id }
}

public struct WorkOverviewRow: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(reference.kind.rawValue):\(reference.id)" }
    public var reference: WorkOverviewReference
    public var title: String
    public var summary: String
    public var detail: String
    public var state: String
    public var updatedAt: String
    public var location: String?
    public var movementAt: String?

    public init(reference: WorkOverviewReference, title: String, summary: String,
                detail: String, state: String, updatedAt: String, location: String? = nil,
                movementAt: String? = nil) {
        self.reference = reference
        self.title = title
        self.summary = summary
        self.detail = detail
        self.state = state
        self.updatedAt = updatedAt
        self.location = location
        self.movementAt = movementAt
    }

    public func stateLabel(at now: Date) -> String {
        if state == "running" {
            return DeskActivityState.execution(.init(deskHandle: nil, status: state,
                updatedAt: updatedAt, lastMovementAt: movementAt), now: now).label
        }
        return state
    }
}

public struct WorkOverview: Codable, Equatable, Sendable {
    public var experienceRevision: Int? = 1
    public var experiences: [Experience]? = nil
    public var needsYouCounts: [WorkOverviewReference.Kind: Int]? = nil
    public var capturedAt: String
    public var now: [WorkOverviewRow]
    public var needsYou: [WorkOverviewRow]
    public var recentlyDone: [WorkOverviewRow]
    public var unavailable: [String]
    public var omittedNow: Int
    public var omittedNeedsYou: Int
    public var omittedRecentlyDone: Int

    public init(capturedAt: String, now: [WorkOverviewRow], needsYou: [WorkOverviewRow],
                recentlyDone: [WorkOverviewRow], unavailable: [String],
                omittedNow: Int = 0, omittedNeedsYou: Int = 0, omittedRecentlyDone: Int = 0) {
        self.capturedAt = capturedAt
        self.now = now
        self.needsYou = needsYou
        self.recentlyDone = recentlyDone
        self.unavailable = unavailable
        self.omittedNow = omittedNow
        self.omittedNeedsYou = omittedNeedsYou
        self.omittedRecentlyDone = omittedRecentlyDone
    }

    private enum CodingKeys: String, CodingKey {
        case experienceRevision, experiences, needsYouCounts, capturedAt, now, needsYou, recentlyDone, unavailable
        case omittedNow, omittedNeedsYou, omittedRecentlyDone
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(experienceRevision, forKey: .experienceRevision)
        try container.encodeIfPresent(experiences, forKey: .experiences)
        try container.encode(capturedAt, forKey: .capturedAt)
        if let needsYouCounts {
            var counts = container.nestedUnkeyedContainer(forKey: .needsYouCounts)
            for (kind, count) in needsYouCounts.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                try counts.encode(kind)
                try counts.encode(count)
            }
        }
        try container.encode(now, forKey: .now)
        try container.encode(needsYou, forKey: .needsYou)
        try container.encode(recentlyDone, forKey: .recentlyDone)
        try container.encode(unavailable, forKey: .unavailable)
        try container.encode(omittedNow, forKey: .omittedNow)
        try container.encode(omittedNeedsYou, forKey: .omittedNeedsYou)
        try container.encode(omittedRecentlyDone, forKey: .omittedRecentlyDone)
    }

    public var needsYouCount: Int { needsYou.count + omittedNeedsYou }

    public var headline: String {
        guard unavailable.isEmpty else { return "Part of the overview is unavailable." }
        let waiting = needsYouCount
        return waiting == 0 ? "Nothing needs you on this overview."
            : "\(waiting) \(waiting == 1 ? "thing needs" : "things need") you."
    }
}

public struct DeskExecutionEvidence: Codable, Equatable, Sendable {
    public var deskHandle: String?
    public var status: String
    public var updatedAt: String?
    public var lastMovementAt: String?

    public init(deskHandle: String?, status: String, updatedAt: String?, lastMovementAt: String? = nil) {
        self.deskHandle = deskHandle
        self.status = status
        self.updatedAt = updatedAt
        self.lastMovementAt = lastMovementAt
    }
}

public enum DeskActivityState: String, Sendable {
    case working, queued, watching, deferred, blocked, stale, unknown, finished, returned

    public static let movementWindow: TimeInterval = 5 * 60

    public static func execution(_ evidence: DeskExecutionEvidence?, now: Date) -> Self {
        guard let evidence else { return .unknown }
        if evidence.status == "queued" { return .queued }
        if evidence.status == "blocked_on_approval" { return .blocked }
        guard evidence.status == "running",
              let movement = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(evidence.lastMovementAt), movement <= now else { return .unknown }
        return now.timeIntervalSince(movement) < movementWindow ? .working : .stale
    }

    public static func item(
        status: String, kind: String, deferred: Bool, updatedAt: String,
        evidence: DeskExecutionEvidence?, now: Date
    ) -> Self {
        if ["done", "canceled"].contains(status) { return .finished }
        let execution = execution(evidence, now: now)
        if execution != .unknown { return execution }
        if deferred { return .deferred }
        if status == "blocked" { return .blocked }
        if evidence?.status == "returned" { return .returned }
        if kind == "watch" { return .watching }
        if ["todo", "next", "watch"].contains(status) { return .queued }
        if status == "now", let updated = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(updatedAt),
           now.timeIntervalSince(updated) >= movementWindow { return .stale }
        return .unknown
    }

    public var label: String {
        switch self {
        case .working: "Working"
        case .queued: "Queued"
        case .watching: "Watching"
        case .deferred: "Deferred"
        case .blocked: "Blocked"
        case .stale: "No recent activity"
        case .unknown: "Activity unknown"
        case .finished: "Finished"
        case .returned: "Work returned, not yet judged"
        }
    }
}

public enum MobileDeskProjectionBounds {
    public static let truncationMark = "…"

    public static func clipped(_ text: String, to limit: Int) -> String {
        let prefix = text.prefix(max(0, limit))
        guard prefix.endIndex != text.endIndex else { return text }
        let head = prefix.dropLast(), words = TextBoundary.words(head)
        return String(head.distance(from: words.endIndex, to: head.endIndex) <= 24 ? words : head) + truncationMark
    }

    public static func isClipped(_ text: String) -> Bool {
        text.hasSuffix(truncationMark)
    }
}
