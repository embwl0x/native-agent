import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnTraceRedactor.swift` | Redacts trace text and structured fields for retained evidence |

/// Scrub named secrets without digests so diagnostics cannot correlate credentials across events. Local previews stay bounded and redacted; compact receipts
/// and phone summaries expose narrower projections.
public enum TurnTraceRedactor {
    public static func redactText(_ value: String) -> String {
        TurnSecretRedactor.redactText(value)
    }

    public static func redactValue(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let fields):
            return .object(Dictionary(uniqueKeysWithValues: fields.map { key, value in
                (key, TurnSecretRedactor.isCredentialName(key) ? .string("[REDACTED_NAMED_SECRET]") : redactValue(value))
            }))
        case .array(let values): return .array(values.map(redactValue))
        case .string(let text): return .string(redactText(text))
        default: return value
        }
    }
}
