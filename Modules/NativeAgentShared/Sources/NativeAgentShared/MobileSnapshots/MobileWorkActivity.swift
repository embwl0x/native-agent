import Foundation
// Blueprint: | `MobileWorkActivity.swift` | Bounded mobile experience projection, activity DTOs and revisioned experience snapshot |

extension Experience {
    public var mobile: Self {
        var copy = self
        if let face {
            copy.face = .init(words: MobileDeskProjectionBounds.clipped(face.words, to: 2_000), artifacts: face.artifacts)
        }
        return copy
    }
}

public struct MobileWorkActivity: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case queued, preparing, working, tool, replying, retrying, waiting, blocked
        case completed, stopped, failed, interrupted, unknown

        public var isTerminal: Bool {
            [.completed, .stopped, .failed, .interrupted].contains(self)
        }
    }

    public struct ContentState: Codable, Hashable, Sendable {
        public var title: String
        public var state: State
        public var status: String
        public var updatedAt: Date
        public var sequence: Int64?

        public init(title: String, state: State, status: String, updatedAt: Date, sequence: Int64? = nil) {
            self.title = title; self.state = state; self.status = status; self.updatedAt = updatedAt
            self.sequence = sequence
        }
    }

    public var id: String
    public var sessionID: String?
    public var startedAt: Date
    public var content: ContentState

    public init(id: String, sessionID: String?, startedAt: Date, content: ContentState) {
        self.id = id; self.sessionID = sessionID; self.startedAt = startedAt; self.content = content
    }

    public static let holds: TimeInterval = 5 * 60

    public var staleDate: Date { content.updatedAt.addingTimeInterval(Self.holds) }

    public static func lastHeard(_ date: Date) -> String {
        let day: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(date) ? .omitted : .abbreviated
        return "Last heard from your Mac at \(date.formatted(date: day, time: .shortened))"
    }
}

public struct MobileWorkActivitySnapshot: Codable, Sendable {
    public var experienceRevision: Int? = 1
    public var experiences: [Experience]? = nil
    public var unavailable: String? = nil
    public var turnSessions: TurnSessionsFace? = nil
    public var activities: [MobileWorkActivity]
    public var pairingFingerprint: String
    public private(set) var pushConfigured = false

    public init(activities: [MobileWorkActivity], pairingFingerprint: String) {
        self.pairingFingerprint = pairingFingerprint
        self.activities = activities
    }
}
