import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnTraceRedactor.swift` | Redacts trace text and structured fields for retained evidence, and a schema, whose fields' names stand as declared |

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

    public static func redactSchema(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let words):
            return .object(Dictionary(uniqueKeysWithValues: words.map { word, value in
                if word == "properties", case .object(let fields) = value { return (word, .object(fields.mapValues(redactSchema))) }
                return (word, TurnSecretRedactor.isCredentialName(word) ? .string("[REDACTED_NAMED_SECRET]") : redactSchema(value))
            }))
        case .array(let values): return .array(values.map(redactSchema))
        default: return redactValue(value)
        }
    }
}
