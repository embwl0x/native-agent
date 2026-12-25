import Foundation
import PersistenceCore
// Blueprint: | `AppToolExecutor+InteractionReceipts.swift` | Shared interaction failures and results |

extension AppToolExecutor {
    static func interactionFailure(
        _ reason: String, _ detail: String, extra: [String: JSONValue] = [:]
    ) -> JSONValue {
        var body: [String: JSONValue] = [
            "status": .string("failed"),
            "reason": .string(reason),
            "detail": .string(detail),
        ]
        body.merge(extra) { own, _ in own }
        return .object(body)
    }

    @MainActor
    func interactionReceipt(
        _ interaction: InlineInteraction, status: String, dataRoot: URL, extra: [String: JSONValue] = [:]
    ) async -> JSONValue {
        let descriptor = await InlineInteractionCoordinator.descriptor(
            for: interaction, dataRoot: dataRoot
        )
        let settled = InlineInteractionCoordinator.receiptEnvelope(interaction).objectValue ?? [:]
        let card = ApprovalCard(interaction, card: InlineCards.model(interaction, descriptor: descriptor),
                                detail: (settled["detail"] ?? settled["error"] ?? settled["reason"])?.stringValue)
        do { return try card.answer(status: status, extra.merging(["decided_by": .string("agent")]) { own, _ in own }) }
        catch {
            return Self.interactionFailure("receipt_unwritten", error.localizedDescription,
                extra: ["interaction_id": .string(interaction.id), "effects": .string("unknown")])
        }
    }
}
