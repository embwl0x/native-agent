import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ScheduleEntry.swift` | One scheduled read as every schedule action answers it, and the list, creation and cancellation around it |

public struct ScheduleEntry: DoorThing {
    public static let kind = "schedule"

    public struct Owed: Codable, Sendable {
        public let at: String
        public let status: String
    }

    public struct Fire: Codable, Sendable {
        public let at: String?
        public let wake: String?
        public let status: String?
        public let reason: String?

        static func unknown(_ reason: String) -> Self { Self(at: nil, wake: nil, status: "unknown", reason: reason) }
    }

    public struct FailedRead: Codable, Sendable {
        public let status: String
        public let since: String
        public let reason: String
    }

    public let id: String
    public let kind: String
    public let name: String?
    public let next: String?
    public let rhythm: JSONValue?
    public let payload: [String: JSONValue]?
    public let delivery: String?
    public let timing: String?
    public let lastFire: Fire?
    public let oldestOwed: Owed?
    public let lastRead: FailedRead?
    public let status: String?
    public let reason: String?

    init(_ time: OneClock.Time, payload: Result<[String: JSONValue], Error>, listing: Bool = false) {
        func stamp(_ date: Date) -> String { NativeTimestampFormat.fractionalUTCOffset(date) }
        id = time.id
        kind = time.owner == "scan" ? "proactive_scan" : "connector_action"
        next = (listing && !time.isPending ? nil : time.deliveryDate).map(stamp)
        rhythm = time.rhythm
        oldestOwed = listing ? time.owed?.min().map { Owed(at: stamp($0), status: "awaiting_owner_result") } : nil
        switch payload {
        case .failure(let error):
            (status, reason) = ("unavailable", error.localizedDescription)
            (name, self.payload, delivery, timing, lastFire, lastRead) = (nil, nil, nil, nil, nil, nil)
        case .success(let saved):
            (status, reason) = (nil, nil)
            name = saved["name"]?.stringValue
            self.payload = saved.filter { !["name", "seen", "made"].contains($0.key) }
            delivery = time.isSourceDriven ? ScheduledReads.onChange : nil
            lastRead = time.failure.map { FailedRead(status: "failed", since: stamp($0.at), reason: $0.words) }
            if !listing || time.owner != "watch" {
                lastFire = nil
            } else if let fire = time.lastSourceFire {
                let at = fire.objectValue?["at"]?.stringValue, wake = fire.objectValue?["wake"]?.stringValue
                let readable = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(at) != nil && (wake == "change" || wake == "clock")
                lastFire = readable ? Fire(at: at, wake: wake, status: nil, reason: nil) : .unknown("The saved watch fire is unreadable.")
            } else if let delivered = time.delivered {
                lastFire = Fire(at: stamp(delivered), wake: "clock", status: nil, reason: nil)
            } else {
                lastFire = .unknown("This watch has no saved fire.")
            }
            timing = !time.isSourceDriven || !listing ? nil : time.sourceDeadline == nil ? "Fires on change."
                : saved["actionId"] == .string(ScheduledReads.calendarAction)
                ? "Fires on change. The next time is a backstop re-read when the next event enters the calendar window."
                : "Fires on change. The next time is a backstop re-read."
        }
    }
}

public struct ScheduleList: DoorAnswer {
    let reads: [ScheduleEntry]
    let count: Int
}

public struct ScheduleCreated: DoorAnswer {
    let read: ScheduleEntry
    var baseline: String?
}

public struct ScheduleCanceled: DoorAnswer {
    let withdrawn: ScheduleEntry
}
