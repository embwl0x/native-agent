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

    func continuationOrigin(of id: String, sessionID: String) async throws -> (envelope: TurnEnvelope, raisingReceipt: String?)? {
        try await continuationOrigin(of: id, in: checkedRows(sessionID))
    }

    func continuationOrigin(of id: String, in read: (rows: [JSONValue], lifeID: String)) async throws
        -> (envelope: TurnEnvelope, raisingReceipt: String?)? {
        return try await Task.detached(priority: .userInitiated) { () throws -> (envelope: TurnEnvelope, raisingReceipt: String?)? in
            for row in read.rows.reversed() {
                guard case .object(let object) = row,
                      case .object(let metadata)? = object["metadata"],
                      metadata["kind"] == .string(InlineInteractionWire.transcriptKind),
                      case .object(let raw)? = metadata[InlineInteractionWire.metadataKey],
                      raw["id"] == .string(id)
                else { continue }
                _ = try TurnRunner.checkedInlineInteraction(in: row, lifeID: read.lifeID)
                guard let envelope = TurnEnvelope.fromPersistedMetadata(metadata["envelope"]) else { return nil }
                return (envelope: envelope, raisingReceipt: metadata["raisingDispatchReceiptId"]?.stringValue)
            }
            return nil
        }.value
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
    func persist(
        _ interaction: InlineInteraction,
        sessionID: String,
        ifRevision expected: Int? = nil,
        expecting: (@Sendable (InlineInteraction) -> Bool)? = nil
    ) async throws {
        try await settle { @MainActor [self] in
            try await TurnRunner.persistInlineInteraction(
                interaction, at: Self.path(sessionID, dataRoot), ifRevision: expected,
                expecting: expecting)
            await ApprovalChatCards.publishInteractionChange(id: interaction.id, sessionID: sessionID, dataRoot: dataRoot)
            InlineInteractionDelivery.notify(sessionID: sessionID, dataRoot: dataRoot)
            ChatTurnCompleted.post(sessionID: sessionID)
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
