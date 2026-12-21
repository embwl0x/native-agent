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

    static func joined(_ acts: [Self]) -> [Self] {
        let order = Dictionary(uniqueKeysWithValues: acts.enumerated().map { index, act in
            (act.id, JSONValue.int(Int64(index + 1)))
        })
        let nested = Set(acts.flatMap { act in
            (act.record.objectValue?["steps"]?.arrayValue ?? []).compactMap { $0.objectValue?["id"]?.stringValue }
        })
        func ordered(_ value: JSONValue) -> JSONValue {
            guard var row = value.objectValue, let id = row["id"]?.stringValue else { return value }
            row["order"] = order[id]
            if let steps = row["steps"]?.arrayValue {
                row["steps"] = .array(steps.compactMap { step in
                    guard let id = step.objectValue?["id"]?.stringValue, order[id] != nil else { return nil }
                    return ordered(step)
                })
            }
            return .object(row)
        }
        return acts.filter { !nested.contains($0.id) }.map { Self(id: $0.id, record: ordered($0.record)) }
    }

    package static func quoted(_ source: String, by id: String, in acts: [Self], reply: String) -> Bool {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var accounts = acts.map(\.record)
        while let account = accounts.popLast()?.objectValue {
            guard account["id"] == .string(id) else {
                if let steps = account["steps"]?.arrayValue { accounts.append(contentsOf: steps) }
                continue
            }
            guard let outcome = account["outcome"] else { return false }
            if let read = outcome.objectValue, read["read_only"] == .bool(true), let coverage = read["coverage"] {
                return coverage == .string("complete") && source == "complete"
                    && !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if let facts = outcome.objectValue?["message_facts"]?.objectValue,
               !["reached", "read"].contains(where: { facts[$0]?.objectValue?["state"] == .string("observed") }) {
                return false
            }
            var pending = [outcome]
            while let value = pending.popLast() {
                switch value {
                case .string(let text): if text.range(of: source, options: .literal) != nil { return true }
                case .object(let fields): pending.append(contentsOf: fields.values)
                case .array(let values): pending.append(contentsOf: values)
                case .int, .double, .bool: if value.scalarText == source { return true }
                case .null: break
                }
            }
            return false
        }
        return false
    }
}
