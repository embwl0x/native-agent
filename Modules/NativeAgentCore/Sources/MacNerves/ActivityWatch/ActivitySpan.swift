import Foundation

// Blueprint: | `ActivitySpan.swift` | `ActivitySpan` and `ActivityCloseReason`: persisted activity intervals, redacted titles and close vocabulary |

public enum ActivityCloseReason: String, Sendable, Codable, CaseIterable {
    case appChange
    case windowChange
    case idle
    case lock
    case sleep
    case quit
    case abandoned
    case observationUnavailable
}

public struct ActivitySpan: Sendable, Equatable, Identifiable {
    public let id: String
    public let startedAt: Double
    public let endedAt: Double?
    public let lastSeenAt: Double
    public let bundleId: String
    public let appName: String
    public let titleRedacted: String?
    public let eventCount: Int
    public let closeReason: ActivityCloseReason?
    public let tzOffsetMin: Int

    public init(
        id: String = UUID().uuidString,
        startedAt: Double,
        endedAt: Double? = nil,
        lastSeenAt: Double,
        bundleId: String,
        appName: String,
        titleRedacted: String? = nil,
        eventCount: Int = 0,
        closeReason: ActivityCloseReason? = nil,
        tzOffsetMin: Int
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.lastSeenAt = lastSeenAt
        self.bundleId = bundleId
        self.appName = appName
        self.titleRedacted = titleRedacted
        self.eventCount = eventCount
        self.closeReason = closeReason
        self.tzOffsetMin = tzOffsetMin
    }

    public var isOpen: Bool { endedAt == nil }

    public var duration: Double { max(0, (endedAt ?? lastSeenAt) - startedAt) }

    public static func tzOffsetMinutes(at date: Date) -> Int {
        TimeZone.autoupdatingCurrent.secondsFromGMT(for: date) / 60
    }
}
