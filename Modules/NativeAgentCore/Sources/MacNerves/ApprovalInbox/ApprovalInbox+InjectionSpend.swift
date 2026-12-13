import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ApprovalInbox+InjectionSpend.swift` | `ApprovalInbox`: `consumeInjectionApproval`, `loadSpends` |

extension ApprovalInbox {
    public static let injectionSpendSchema = "mac-injection-approval-spend.v1"

    nonisolated var injectionSpendPath: URL { Self.injectionSpendPath(root: root) }

    public func consumeInjectionApproval(
        id: String,
        digest: String,
        tool: String,
        surface: String
    ) async -> ApprovalEffectSpendOutcome {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return .unavailable }
        return await consumeApprovedEffect(id: id, marker: [
            "digest": .string(digest), "tool": .string(tool),
            "surface": .string(surface), "spentAt": .string(NativeTimestampFormat.fractionalUTCOffset(Date())),
        ], at: injectionSpendPath, schema: Self.injectionSpendSchema, actionField: "tool")
    }
}
