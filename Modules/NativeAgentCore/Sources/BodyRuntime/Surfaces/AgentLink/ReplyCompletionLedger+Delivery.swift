import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ReplyCompletionLedger+Delivery.swift` | Retained reply delivery reconciliation, artifact acceptance and terminal receipts. |

extension ReplyCompletionLedger {
    public func reconcileSavedDeliveries(sender: any AgentBridgeCompletionSending, client: TurnRunner,
                                        notifyRequestedResult: Bool = true) async throws {
        for row in try await reconciliationRows() where ["owed", "sent_unconfirmed", "delivered"].contains(row.status) && !row.routeSettled {
            guard let response = row.response, let route = row.route else { continue }
            if route.surface == AgentConversationStore.heldReplySurface {
                if row.status == "delivered" { continue }
                do {
                    guard let session = route.sessionId, let owner = route.destinationId,
                          let peer = try AgentPeerStore(dataRoot: dataRoot).list().first(where: { $0.id == owner }) else {
                        throw AgentConversationStore.Failure(message: "The saved held-answer route has no available contact identity or conversation.")
                    }
                    let turn = TurnRequest(message: "", sessionID: session, surface: "chat",
                        envelope: .native("completion.hold"), pinnedRunID: response.runId).turn(dataRoot: dataRoot)
                    try await AgentContactHeldAnswer.complete(dataRoot: dataRoot, peer: peer, session: session,
                        deliveryID: row.id, requestDigest: row.digest, response: response, client: client, turn: turn, lifecycle: self)
                } catch is CancellationError { throw CancellationError() }
                catch let unheld {
                    do {
                        try await recordDelivery(.init(status: "owed", surface: route.surface, delivery: "held_for_contact", artifactCount: 0,
                            attempts: 0, reason: unheld.localizedDescription), deliveryId: row.id, requestDigest: row.digest)
                    } catch { nativeLog("Completion %@: %@ Its row did not take that: %@", row.id, unheld.localizedDescription, error.localizedDescription) }
                }
                continue
            }
            if row.status == "delivered", route.kind == .local || route.kind == .callerResult { continue }
            let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
            let deliveryTurn = TurnRequest(message: answer, sessionID: response.sessionId, surface: route.surface,
                envelope: .native("completion.delivery"), pinnedRunID: response.runId).turn(dataRoot: dataRoot)
            _ = await AgentBridgeCompletionRouter.deliverAnswer(turn: deliveryTurn, deliveryId: row.id, requestDigest: row.digest, text: answer,
                attachments: response.attachments ?? [], route: route, client: client, sender: sender, lifecycle: self,
                notifyRequestedResult: notifyRequestedResult)
        }
    }

    @discardableResult
    static func letGoReplies(deliveryIDs: Set<String>, outcome: String, dataRoot: URL) async throws -> Set<String> {
        var released: Set<String> = []
        for door in doors {
            let owner = ReplyCompletionLedger(door: door, dataRoot: dataRoot)
            for id in deliveryIDs {
                let didRelease: Bool = try await owner.holding(id) {
                    guard var state = try owner.load(id), replyIsOwed(state.status) || state.status == "failed_before_answer" else { return false }
                    state.phase = .settled
                    state.delivery = AgentBridgeCompletionDelivery(status: "let_go", surface: state.route?.surface ?? "", delivery: "desk",
                        artifactCount: 0, attempts: 0, reason: outcome)
                    state.updatedAt = nowISO()
                    try owner.write(state)
                    return true
                }
                if didRelease { released.insert(id) }
            }
        }
        return released
    }

    func deliveryAdmission(deliveryId: String, requestDigest: String) async throws
        -> (response: ChatResponse?, priorVerdict: String?, letGo: AgentBridgeCompletionDelivery?) {
        guard let state = try load(deliveryId) else { throw LifecycleError.claimMissing }
        try Self.requireDigest(state, requestDigest)
        return (state.response,
            state.status == "delivered" ? "completed" : state.status == "sent_unconfirmed" ? "sent_unconfirmed" : nil,
            state.permitsDelivery ? nil : state.delivery)
    }

    func cachedRequestDigest(deliveryId: String) async throws -> String? {
        guard let state = try load(deliveryId), state.response != nil else { return nil }
        return state.requestDigest
    }

    func admitCallerResult(
        deliveryId: String, requestDigest: String, artifact: AgentBridgeCompletionArtifact,
        append: @Sendable () async -> AgentBridgeTransportResult
    ) async throws -> AgentBridgeTransportResult {
        try await holding(deliveryId) {
            guard let state = try load(deliveryId) else { throw LifecycleError.responseMissing }
            try Self.requireDigest(state, requestDigest)
            if let delivery = state.delivery, ["let_go", "stopped"].contains(delivery.status) { return .settled(delivery) }
            guard state.response != nil,
                  state.phase == .responseCached || state.phase == .settled else {
                throw LifecycleError.responseMissing
            }
            if let retained = state.artifacts[artifact.id] {
                guard retained.kind == artifact.kind, retained.retrySafe else { return .outcomeUnknown(reason: "conflict") }
                if retained.phase == .accepted { return .alreadyAccepted }
            }
            return await append()
        }
    }

    public func recordDelivery(
        _ delivery: AgentBridgeCompletionDelivery,
        deliveryId: String,
        requestDigest: String
    ) async throws {
        try await holding(deliveryId) {
            guard var state = try load(deliveryId) else { throw LifecycleError.responseMissing }
            try Self.requireDigest(state, requestDigest)
            guard !["let_go", "stopped"].contains(state.delivery?.status ?? "") else { return }
            guard state.delivery?.status != "completed" || delivery.status != "owed" else { return }
            guard state.phase != .settled || state.delivery != delivery else { return }
            state.phase = delivery.status == "stopped" ? .stopped : .settled
            state.delivery = delivery
            state.ownerInstanceId = ownerInstanceId
            state.updatedAt = Self.nowISO()
            try write(state)
        }
    }
}
