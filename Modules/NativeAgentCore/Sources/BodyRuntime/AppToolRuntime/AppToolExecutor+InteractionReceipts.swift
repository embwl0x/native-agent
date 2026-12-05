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
        _ interaction: InlineInteraction,
        action: String,
        status: String,
        posture: QuietPosture,
        surface: String,
        dataRoot: URL,
        extra: [String: JSONValue] = [:]
    ) async -> JSONValue {
        let descriptor = await InlineInteractionCoordinator.descriptor(
            for: interaction, dataRoot: dataRoot
        )
        let card = InlineCards.model(interaction, descriptor: descriptor)
        var body: [String: JSONValue] = [
            "status": .string(status),
            "interaction_id": .string(interaction.id),
            "action": .string(action),
            "card": .object([
                "title": .string(card.title),
                "state": .string(card.state.rawValue),
                "why": .string(card.why),
                "primary": .string(card.primaryLabel),
                "secondary": .string(card.secondaryLabel),
                "scope_lines": .array(card.scopeLines.map { .string($0) }),
                "outcome": card.outcome.map { JSONValue.string($0) } ?? .null,
                "outcome_meta": card.outcomeMeta.map { JSONValue.string($0) } ?? .null,
                "can_retry": .bool(card.canRetry),
                "revision": .int(Int64(interaction.revision)),
            ]),
            "receipt": InlineInteractionCoordinator.receiptEnvelope(interaction),
            "trust_mode": .string(posture.name),
            "surface": .string(surface),
            "decided_by": .string("agent"),
            "note": .string(
                "Resolved through the same card coordinator a tap uses — the "
                + "control's owner was re-asked, and nothing was brought forward or clicked."),
        ]
        for (key, value) in extra { body[key] = value }
        return .object(body)
    }
}
