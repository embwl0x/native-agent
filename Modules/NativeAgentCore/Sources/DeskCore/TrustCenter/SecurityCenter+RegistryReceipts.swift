import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SecurityCenter+RegistryReceipts.swift` | `SecurityCenter`: `receiptSummary` |

extension SecurityCenter {
    package nonisolated static func receiptSummary(_ value: JSONValue) throws -> SecurityReceiptSummary {
        guard case .object(let obj) = value else {
            throw PersistenceCoreError.ioFailure("The receipt must be a JSON object.")
        }
        func required(_ key: String) -> String? {
            guard let value = obj[key]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }
        guard let id = required("id"),
              let at = required("created_at"),
              let tool = required("tool"),
              let surface = required("surface"),
              let risk = required("risk") else {
            throw PersistenceCoreError.ioFailure("Required receipt identity or display fields are missing.")
        }
        let authority = try SecurityToolEnvelope.receiptAuthority(in: obj)
        let reasons = JSONValue.trimmedScalarTextArray(obj["reasons"])
        return SecurityReceiptSummary(
            id: id,
            at: at,
            tool: tool,
            surface: surface,
            decision: authority.decision,
            risk: risk,
            reason: SecurityReason.firstCause(in: reasons.map(SecurityReason.init(persistedValue:))),
            fullMacYoloAuthority: authority.fullMac,
            commandSignatureVerified: authority.signatureVerified
        )
    }
}
