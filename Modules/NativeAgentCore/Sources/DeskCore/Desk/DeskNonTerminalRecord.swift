import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskNonTerminalRecord.swift` | Decode and retain persisted live Desk rows |

/// Retain preterminal status because terminal live rows cannot supply a reopening target.
struct DeskNonTerminalRecord: Sendable, Equatable {
    var status: DeskStatus
    var blockedReason: String?
    var waitingOn: String?

    func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = ["status": .string(status.rawValue)]
        if let blockedReason, !blockedReason.isEmpty { obj["blockedReason"] = .string(blockedReason) }
        if let waitingOn, !waitingOn.isEmpty { obj["waitingOn"] = .string(waitingOn) }
        return .object(obj)
    }

    static func fromJSON(_ value: JSONValue) -> DeskNonTerminalRecord? {
        guard case .object(let obj) = value,
              case .string(let raw)? = obj["status"],
              let status = DeskStatus(rawValue: raw), !status.isTerminal,
              DeskJSON.optionalStringsAreValid(obj, keys: ["blockedReason", "waitingOn"]) else { return nil }
        return DeskNonTerminalRecord(status: status, blockedReason: obj["blockedReason"]?.stringValue, waitingOn: obj["waitingOn"]?.stringValue)
    }
}
