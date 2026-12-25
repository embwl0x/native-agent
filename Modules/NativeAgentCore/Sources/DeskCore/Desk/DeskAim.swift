import Foundation
import PersistenceCore
// Blueprint: | `DeskAim.swift` | What the user would call a piece of work finished: when it is met, what it is compared against and what would end it unmet, read from the older spellings of the same thing |

public struct DeskAim: Codable, Sendable, Equatable {
    public var met: String
    public var against: String?
    public var unless: String?

    public init?(met: String?, against: String? = nil, unless: String? = nil) {
        func said(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let met = said(met) else { return nil }
        self.met = met
        self.against = said(against)
        self.unless = said(unless)
    }

    public init?(_ value: JSONValue?) {
        guard let fields = value?.objectValue, Set(fields.keys).isSubset(of: ["met", "against", "unless"]),
              DeskJSON.optionalStringsAreValid(fields, keys: ["met", "against", "unless"]) else { return nil }
        self.init(met: fields["met"]?.stringValue, against: fields["against"]?.stringValue, unless: fields["unless"]?.stringValue)
    }

    public var json: JSONValue {
        var fields: [String: JSONValue] = ["met": .string(met)]
        DeskJSON.put(("against", against), ("unless", unless), in: &fields)
        return .object(fields)
    }

    static func reworded(_ saved: JSONValue) -> JSONValue {
        if case .array(let rows) = saved { return .array(rows.map(reworded)) }
        guard case .object(var fields) = saved else { return saved }
        for key in ["pursuit", "ref", "refs", "items"] { fields[key] = fields[key].map(reworded) }
        if let aim = DeskAim(met: fields["doneLooksLike"]?.stringValue, unless: fields["abandonCondition"]?.stringValue) {
            for key in ["doneLooksLike", "abandonCondition", "maxSessions", "maxDays"] { fields[key] = nil }
            fields["aim"] = aim.json
        } else if fields["kind"] == .string("step"), let until = fields["until"]?.stringValue, MyQueue.Until(until) == nil {
            fields["aim"] = fields["aim"] ?? DeskAim(met: until)?.json
            fields["until"] = fields["rhythm"] == nil ? nil : MyQueue.Until.standing.stored.map(JSONValue.string)
        }
        return .object(fields)
    }

    func merging(_ other: DeskAim?) -> DeskAim {
        var merged = self
        merged.against = against ?? other?.against
        merged.unless = unless ?? other?.unless
        return merged
    }
}
