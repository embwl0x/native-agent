import Foundation
import PersistenceCore
// Blueprint: | `Cadence.swift` | Decode and encode checked recurrence |

public struct Cadence: Sendable, Equatable {
    public var mode: CadenceMode
    public var interval: String?
    public var nextRefreshAt: String?
    public var lastRefreshAt: String?
    public var staleAfter: String?
    public var refreshSources: [String]

    public init(
        mode: CadenceMode = .on_ask,
        interval: String? = nil,
        nextRefreshAt: String? = nil,
        lastRefreshAt: String? = nil,
        staleAfter: String? = nil,
        refreshSources: [String] = []
    ) {
        self.mode = mode
        self.interval = interval
        self.nextRefreshAt = nextRefreshAt
        self.lastRefreshAt = lastRefreshAt
        self.staleAfter = staleAfter
        self.refreshSources = refreshSources
    }

    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = ["mode": .string(mode.rawValue)]
        if let interval, !interval.isEmpty { obj["interval"] = .string(interval) }
        if let nextRefreshAt, !nextRefreshAt.isEmpty { obj["nextRefreshAt"] = .string(nextRefreshAt) }
        if let lastRefreshAt, !lastRefreshAt.isEmpty { obj["lastRefreshAt"] = .string(lastRefreshAt) }
        if let staleAfter, !staleAfter.isEmpty { obj["staleAfter"] = .string(staleAfter) }
        if !refreshSources.isEmpty { obj["refreshSources"] = .array(refreshSources.map { .string($0) }) }
        return .object(obj)
    }

    public static func fromJSON(_ value: JSONValue) -> Cadence? {
        guard case .object(let obj) = value,
              let raw = obj["mode"]?.stringValue, let mode = CadenceMode(rawValue: raw),
              DeskJSON.optionalStringsAreValid(obj, keys: ["interval", "nextRefreshAt", "lastRefreshAt", "staleAfter"]),
              let sources = DeskJSON.strings(obj["refreshSources"]) else { return nil }
        for key in ["interval", "staleAfter"] {
            if let text = obj[key]?.stringValue, DeskPage.parseDuration(text) == nil { return nil }
        }
        for key in ["nextRefreshAt", "lastRefreshAt"] {
            if let text = obj[key]?.stringValue, DeskClock.parseISO(text) == nil { return nil }
        }
        return Cadence(
            mode: mode,
            interval: obj["interval"]?.stringValue,
            nextRefreshAt: obj["nextRefreshAt"]?.stringValue,
            lastRefreshAt: obj["lastRefreshAt"]?.stringValue,
            staleAfter: obj["staleAfter"]?.stringValue,
            refreshSources: sources
        )
    }
}
