import Foundation
import PersistenceCore
// Blueprint: | `NotifyPolicy.swift` | Decode and encode checked notification policy |

public struct NotifyPolicy: Sendable, Equatable {
    public var level: NotifyLevel
    public var on: [String]
    public var cooldown: String?
    public var lastNotifiedAt: String?
    public var notifyReason: String?

    public init(
        level: NotifyLevel = .quiet,
        on: [String] = [],
        cooldown: String? = nil,
        lastNotifiedAt: String? = nil,
        notifyReason: String? = nil
    ) {
        self.level = level
        self.on = on
        self.cooldown = cooldown
        self.lastNotifiedAt = lastNotifiedAt
        self.notifyReason = notifyReason
    }

    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = ["level": .string(level.rawValue)]
        if !on.isEmpty { obj["on"] = .array(on.map { .string($0) }) }
        if let cooldown, !cooldown.isEmpty { obj["cooldown"] = .string(cooldown) }
        if let lastNotifiedAt, !lastNotifiedAt.isEmpty { obj["lastNotifiedAt"] = .string(lastNotifiedAt) }
        if let notifyReason, !notifyReason.isEmpty { obj["notifyReason"] = .string(notifyReason) }
        return .object(obj)
    }

    public static func fromJSON(_ value: JSONValue) -> NotifyPolicy? {
        guard case .object(let obj) = value,
              let raw = obj["level"]?.stringValue, let level = NotifyLevel(rawValue: raw),
              DeskJSON.optionalStringsAreValid(obj, keys: ["cooldown", "lastNotifiedAt", "notifyReason"]),
              let on = DeskJSON.strings(obj["on"]),
              on.allSatisfy({ ["state_change", "blocked", "done", "explicit"].contains($0) }) else { return nil }
        if let cooldown = obj["cooldown"]?.stringValue, DeskPage.parseDuration(cooldown) == nil { return nil }
        if let last = obj["lastNotifiedAt"]?.stringValue, DeskClock.parseISO(last) == nil { return nil }
        return NotifyPolicy(
            level: level,
            on: on,
            cooldown: obj["cooldown"]?.stringValue,
            lastNotifiedAt: obj["lastNotifiedAt"]?.stringValue,
            notifyReason: obj["notifyReason"]?.stringValue
        )
    }
}
