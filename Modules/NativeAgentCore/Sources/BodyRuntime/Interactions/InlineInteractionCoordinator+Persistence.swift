import SenseCore
import Foundation
import MindCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import DeskCore
// Blueprint: | `InlineInteractionCoordinator+Persistence.swift` | Checked same-row persistence and originating envelopes |
extension InlineInteractionCoordinator {
    nonisolated static func path(_ sessionID: String, _ dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent(
                "\(NativeAgentChatSessionID.normalizedPathComponent(sessionID) ?? sessionID).jsonl"
            )
    }
    public func originEnvelope(
        of id: String, sessionID: String) async throws -> TurnEnvelope? {
        try await continuationOrigin(of: id, sessionID: sessionID)?.envelope
    }

    func continuationOrigin(of id: String, sessionID: String) async throws -> Origin? {
        try await savedCard(id, sessionID: sessionID).origin.get()
    }
    func require(
        id: String, sessionID: String) async throws -> InlineInteraction {
        guard let found = try await interaction(id: id, sessionID: sessionID)
        else { throw ResolveError.notFound }
        return found
    }
    func checkRevision(
        _ interaction: InlineInteraction, _ expected: Int?
    ) throws {
        guard let expected else { return }
        guard expected == interaction.revision else {
            throw ResolveError.staleRevision(expected: expected, actual: interaction.revision)
        }
    }
    func persistTransition(
        _ interaction: InlineInteraction,
        from predecessor: InlineInteraction.Continuation.ResumeState,
        sessionID: String) async throws {
        let expectedRevision = interaction.revision
        try await persist(
            interaction, sessionID: sessionID,
            expecting: { current in
                current.revision == expectedRevision
                    && current.continuation?.state == predecessor
            }
        )
    }
    @discardableResult
    func persist(
        _ interaction: InlineInteraction,
        sessionID: String,
        ifRevision expected: Int? = nil,
        expecting: (@Sendable (InlineInteraction) -> Bool)? = nil
    ) async throws -> InlineInteraction {
        try await settle { @MainActor [self] in
            let saved = try await TurnRunner.persistInlineInteraction(
                interaction, at: Self.path(sessionID, dataRoot), ifRevision: expected,
                expecting: expecting)
            await ApprovalChatCards.publishInteractionChange(id: interaction.id, sessionID: sessionID, dataRoot: dataRoot)
            InlineInteractionDelivery.notify(sessionID: sessionID, dataRoot: dataRoot)
            ChatTurnCompleted.post(sessionID: sessionID)
            return saved
        }
    }
    func reconcileDecision(_ saved: InlineInteraction, sessionID: String) {
        let id = "interaction:" + saved.id
        switch saved.state {
        case .settled:
            ForPerson.recordAnswer(dataRoot, id, evidence: .init(source: Matter.messages(sessionID), id: saved.id))
        case .declined, .superseded:
            ForPerson.recordAnswer(dataRoot, id, evidence: nil, letGo: .cancelled)
        default: return
        }
    }
    public nonisolated static func receiptEnvelope(_ interaction: InlineInteraction) -> JSONValue {
        TurnRunner.inlineInteractionReceiptEnvelope(interaction)
    }
}
