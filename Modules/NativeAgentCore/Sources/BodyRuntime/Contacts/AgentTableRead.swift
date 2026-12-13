import Foundation
// Blueprint: | `AgentTableRead.swift` | A contact's observed Desk and Table reads or mutations. |

public struct AgentTableRead: Codable, Sendable, Equatable {
    public let at: Date
    public let piece: String?
    public let title: String?
    public let action: String?

    public init(at: Date, piece: String?, title: String?, action: String? = nil) {
        (self.at, self.piece, self.title, self.action) = (at, piece, title, action)
    }

    public func words(desk: String) -> String {
        let calendar = Calendar.current
        let day = calendar.isDateInToday(at) ? "today" : calendar.isDateInYesterday(at) ? "yesterday"
            : "on " + at.formatted(.dateTime.month(.abbreviated).day())
        return (action ?? "read") + " " + (title ?? piece ?? desk) + " " + day + " at " + at.formatted(date: .omitted, time: .shortened)
    }
}
