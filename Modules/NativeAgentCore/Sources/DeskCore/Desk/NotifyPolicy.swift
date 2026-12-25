import Foundation
import PersistenceCore
// Blueprint: | `NotifyPolicy.swift` | Decode and encode checked notification policy |

public struct NotifyPolicy: Sendable, Equatable {
    public static let explicitTrigger = "explicit"
    public static let triggerNames = ["state_change", "blocked", "done", explicitTrigger]

    public var level: NotifyLevel
    public var on: [String]
    public var cooldown: String?
    public var lastNotifiedAt: String?
    public var requested: Bool?
    public var notifyReason: String?

    package var isExplicitOnly: Bool {
        !on.isEmpty && on.allSatisfy { $0 == Self.explicitTrigger }
    }

    static func unsupportedTrigger(in triggers: [String]) -> String? {
        triggers.first { !triggerNames.contains($0) }
    }

    public init(
        level: NotifyLevel = .quiet,
        on: [String] = [],
        cooldown: String? = nil,
        lastNotifiedAt: String? = nil,
        requested: Bool? = nil,
        notifyReason: String? = nil
    ) {
        self.level = level
        self.on = on
        self.cooldown = cooldown
        self.lastNotifiedAt = lastNotifiedAt
        self.requested = requested
        self.notifyReason = notifyReason
    }

    public func toJSON(includingRequest: Bool = true) -> JSONValue {
        var obj: [String: JSONValue] = ["level": .string(level.rawValue)]
        if !on.isEmpty { obj["on"] = .array(on.map { .string($0) }) }
        if let cooldown, !cooldown.isEmpty { obj["cooldown"] = .string(cooldown) }
        if let lastNotifiedAt, !lastNotifiedAt.isEmpty { obj["lastNotifiedAt"] = .string(lastNotifiedAt) }
        if includingRequest, let requested { obj["requested"] = .bool(requested) }
        if let notifyReason, !notifyReason.isEmpty { obj["notifyReason"] = .string(notifyReason) }
        return .object(obj)
    }

    public static func fromJSON(_ value: JSONValue) -> NotifyPolicy? {
        guard case .object(let obj) = value,
              let raw = obj["level"]?.stringValue, let level = NotifyLevel(rawValue: raw),
              DeskJSON.optionalStringsAreValid(obj, keys: ["cooldown", "lastNotifiedAt", "notifyReason"]),
              let on = DeskJSON.strings(obj["on"]),
              unsupportedTrigger(in: on) == nil else { return nil }
        if let cooldown = obj["cooldown"]?.stringValue, DeskPage.parseDuration(cooldown) == nil { return nil }
        if let last = obj["lastNotifiedAt"]?.stringValue, DeskClock.parseISO(last) == nil { return nil }
        return NotifyPolicy(
            level: level,
            on: on,
            cooldown: obj["cooldown"]?.stringValue,
            lastNotifiedAt: obj["lastNotifiedAt"]?.stringValue,
            requested: obj["requested"]?.boolValue,
            notifyReason: obj["notifyReason"]?.stringValue
        )
    }
}
