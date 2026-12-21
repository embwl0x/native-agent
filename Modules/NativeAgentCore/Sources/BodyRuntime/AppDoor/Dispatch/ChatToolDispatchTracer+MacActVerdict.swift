import PersistenceCore
import SenseCore
// Blueprint: | `ChatToolDispatchTracer+MacActVerdict.swift` | `macActVerdict`: a Mac act's compact receipt verdict, read from its final result, with what was seen after it and how its declared expectation was judged |

extension ChatToolDispatchTracer {
    static func macActVerdict(_ result: JSONValue, args: [String: JSONValue]) -> JSONValue {
        let receipt = result.objectValue ?? [:]
        let act = receipt["result"]?.objectValue ?? receipt
        let detail = act["detail"]?.objectValue ?? [:]
        let output = act["output"]?.objectValue ?? [:]
        func scalar(_ value: JSONValue?) -> JSONValue? {
            switch value {
            case .string(let text)?:
                var bounded = Substring(ChatSecretRedactor.redactText(text))
                while bounded.utf8.count > 160 { bounded = bounded.dropLast() }
                return bounded.isEmpty ? nil : .string(String(bounded))
            case .int(let number)?: return .int(number)
            case .bool(let flag)?: return .bool(flag)
            default: return nil
            }
        }
        var verdict: [String: JSONValue] = [:]
        verdict["reason"] = [detail["error"], detail["status_reason"], output["status"], act["status"], receipt["reason"], receipt["status"]]
            .lazy.compactMap(scalar).first
        verdict["status"] = scalar(receipt["status"])
        verdict["verification"] = scalar(act["verification"])
        verdict["saw"] = scalar(detail["saw"])
        verdict["expectation"] = scalar(detail["expectation"])
        verdict["world"] = scalar(receipt["world"] ?? act["world"])
        verdict["effects"] = scalar(receipt["effects"] ?? act["effects"])
        verdict["app"] = scalar(args["app"])
        verdict["handle"] = scalar(args["handle"])
        verdict["frame_id"] = scalar(args["frame_id"] ?? args["image"])
        verdict["target"] = scalar(args["target"])
        for key in ["requested_events_emitted", "steps_completed", "steps_total", "failed_step", "first_unverified_step"] {
            if case .int(let number)? = detail[key] { verdict[key] = .int(number) }
        }
        return .object(verdict)
    }
}
