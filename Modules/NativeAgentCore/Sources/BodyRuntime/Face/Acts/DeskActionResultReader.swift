import MacNerves
import PersistenceCore
// Blueprint: | `DeskActionResultReader.swift` | Interpret tool receipts for Desk actions |

public enum DeskActionResultReader {
    public static func read(_ value: JSONValue, fallback: String) -> DeskActionOutcome {
        let reply = ToolResult(value)
        guard case .object(let obj) = reply.payload else {
            return DeskActionOutcome(ok: false, message: "\(fallback): unreadable tool result")
        }
        func text(_ keys: [String]) -> String? {
            for key in keys {
                if case .string(let s)? = obj[key], !s.isEmpty { return s }
            }
            return nil
        }
        let result = reply.outcome
        switch result {
        case .succeeded:
            return DeskActionOutcome(ok: true, message: text(["confirmation", "summary"]) ?? fallback)
        case .refused:
            return DeskActionOutcome(ok: false, message: text(["reason"]) ?? "\(fallback) refused")
        case .failed, .cancelled, .timeout:
            return DeskActionOutcome(
                ok: false,
                message: text(["reason", "detail", "fix"]) ?? "\(fallback) \(result.receipt.label.lowercased())")
        case .unknown:
            return DeskActionOutcome(
                ok: false,
                message: obj["world_evidence"]?.objectValue?["reason"]?.stringValue ?? "\(fallback): result unconfirmed")
        }
    }
}
