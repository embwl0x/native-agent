import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PlanUse+Observation.swift` | Private references to the dated fields of an account reading, compared only within the same sign-in |

extension PlanUse {
    package func observation(at now: Date) throws -> JSONValue {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var fields: [String: JSONValue] = [:]
        for (key, fact) in facts where fact.stands(at: now) {
            let field = SHA256Hex.of(utf8: account + "/" + key)
            let value: Data
            if case let .resets(count, credits) = fact.value {
                value = Data(resets(credits, count: count, now: now).utf8)
            } else {
                value = try encoder.encode(fact.value)
            }
            fields[field] = .array([.double(fact.at.timeIntervalSince1970), .string(SHA256Hex.of(Data(field.utf8) + value))])
        }
        return .object(["provider": .string(provider), "binding": .string(SHA256Hex.of(utf8: account)), "fields": .object(fields)])
    }
}
