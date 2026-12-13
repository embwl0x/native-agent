import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MemoryManagerAct.swift` | Act evidence presented for memory and promise judgment |

public struct MemoryManagerAct: Sendable, Equatable {
    public let id: String
    public let record: JSONValue

    public init(id: String, record: JSONValue) {
        self.id = id; self.record = record
    }

    public var digestEvidence: Self { Self(id: id, record: Self.redactDigestEvidence(record)) }

    public static func redactDigestEvidence(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): return .string(TurnSecretRedactor.redactText(text))
        case .array(let rows): return .array(rows.map(redactDigestEvidence))
        case .object(let fields):
            return .object(Dictionary(fields.map { key, field in
                let safeKey = TurnSecretRedactor.redactText(key)
                let secret = safeKey != key || TurnSecretRedactor.isCredentialName(key)
                    || NativeAgentSecretRedactor.isSecretName(key, use: .scriptInput)
                return (safeKey, secret && field != .null ? .string("[REDACTED_NAMED_SECRET]") : redactDigestEvidence(field))
            }, uniquingKeysWith: { _, _ in .string("[REDACTED_NAMED_SECRET]") }))
        default: return value
        }
    }

    public func contains(_ source: String) -> Bool {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var pending = [record.objectValue?["receipt"], record.objectValue?["result"]].compactMap { $0 }
        while let value = pending.popLast() {
            switch value {
            case .string(let text): if text.contains(source) { return true }
            case .object(let fields): pending.append(contentsOf: fields.values)
            case .array(let values): pending.append(contentsOf: values)
            default: break
            }
        }
        return false
    }
}
