import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ReplyCompletionLedger+Delivery.swift` | Retained reply delivery reconciliation, artifact acceptance and terminal receipts. |

extension ReplyCompletionLedger {
    public func reconcileSavedDeliveries(sender: any AgentBridgeCompletionSending, client: SwiftNativeChatOrchestrationClient,
                                        notifyRequestedResult: Bool = true) async throws {
        for row in try await reconciliationRows() where ["owed", "sent_unconfirmed", "delivered"].contains(row.status) && !row.routeSettled {
            guard let response = row.response else { continue }
            guard let route = row.route else {
                // A saved answer cannot establish its destination. Keep this receipt owed and expose its own repair without blocking peers.
                let path = stateURL(row.id)
                RepairOwed.owe(dataRoot, id: row.id + ":route", kind: .message,
                    evidence: [.init(source: "codex-completion-lifecycle", id: row.id)],
                    operation: "completion.route:" + row.id, owner: path.path,
                    words: "Completion \(row.id) has a saved answer but no saved return route; no delivery was attempted.",
                    lever: "Restore this receipt's exact originating route from its retained evidence before reconciling delivery.")
                continue
            }
            if route.surface == AgentConversationStore.heldReplySurface {
                // Completion ends at the handoff to the held owner. Recovery repairs that handoff, never dispatches a second send.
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
                    RepairOwed.settle(dataRoot, operation: "completion.hold:" + row.id,
                        evidence: .init(source: "codex-completion-lifecycle", id: row.id))
                } catch {
                    RepairOwed.owe(dataRoot, id: row.id + ":hold", kind: .message, operation: "completion.hold:" + row.id,
                        owner: stateURL(row.id).path, words: "The contact answer could not be held: " + error.localizedDescription,
                        lever: "Repair the saved contact, answer or held exchange; do not repeat its work or send it through another door.")
                }
                continue
            }
            // A delivered answer is revisited only to settle its route's journal. A door on this Mac keeps none, so delivered is its end:
            // revisiting it would read the asking conversation whole, every pass, for every answer ever delivered.
            if row.status == "delivered", route.kind == .local || route.kind == .callerResult { continue }
            RepairOwed.settle(dataRoot, operation: "completion.route:" + row.id,
                evidence: .init(source: "codex-completion-lifecycle", id: row.id))
            let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
            let deliveryTurn = TurnRequest(message: answer, sessionID: response.sessionId, surface: route.surface,
                envelope: .native("completion.delivery"), pinnedRunID: response.runId).turn(dataRoot: dataRoot)
            _ = await AgentBridgeCompletionRouter.deliverAnswer(turn: deliveryTurn, deliveryId: row.id, requestDigest: row.digest, text: answer,
                attachments: response.attachments ?? [], route: route, client: client, sender: sender, lifecycle: self,
                notifyRequestedResult: notifyRequestedResult)
        }
    }

    @discardableResult
    public static func letGoReplies(deliveryIDs: Set<String>, outcome: String, dataRoot: URL, configRoot: URL) async throws -> Set<String> {
        var released: Set<String> = []
        for directory in CodexCompletionReadout.directories(configRoot: configRoot, dataRoot: dataRoot) {
            let owner = ReplyCompletionLedger(receiptURL: directory.deletingLastPathComponent().appendingPathComponent("receipts.jsonl"), dataRoot: dataRoot)
            for id in deliveryIDs {
                let path = owner.stateURL(id)
                do { _ = try FileManager.default.attributesOfItem(atPath: path.path) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { continue }
                let didRelease = try await SwiftNativePersistenceCore.withFileLock(path) {
                    guard var state = try await owner.loadState(path) else { return false }
                    let status = CodexCompletionReadout(state).status
                    guard CodexCompletionReadout.replyIsOwed(status) || status == "failed_before_answer" else { return false }
                    state.phase = .settled
                    state.delivery = AgentBridgeCompletionDelivery(status: "let_go", surface: state.route?.surface ?? "", delivery: "desk",
                        artifactCount: 0, attempts: 0, reason: outcome)
                    state.updatedAt = Self.nowISO()
                    try await owner.write(state, to: path)
                    return true
                }
                if didRelease { released.insert(id) }
            }
        }
        return released
    }

    func deliveryAdmission(deliveryId: String, requestDigest: String) async throws
        -> (response: ChatResponse?, priorVerdict: String?, letGo: AgentBridgeCompletionDelivery?) {
        guard let state = try await loadState(stateURL(deliveryId)) else { throw LifecycleError.claimMissing }
        try Self.requireDigest(state, requestDigest)
        let decision = CodexCompletionReadout(state)
        return (state.response,
            decision.status == "delivered" ? "completed" : decision.status == "sent_unconfirmed" ? "sent_unconfirmed" : nil,
            decision.permitsDelivery ? nil : state.delivery)
    }

    func cachedRequestDigest(deliveryId: String) async throws -> String? {
        guard let state = try await loadState(stateURL(deliveryId)), state.response != nil else { return nil }
        return state.requestDigest
    }

    /// Let-go and append admission share the delivery lock. Retained tasks own idempotence; historical artifact verdicts remain authoritative evidence.
    func admitCallerResult(
        deliveryId: String, requestDigest: String, artifact: AgentBridgeCompletionArtifact,
        append: @Sendable () async -> AgentBridgeTransportResult
    ) async throws -> AgentBridgeTransportResult {
        let path = stateURL(deliveryId)
        return try await SwiftNativePersistenceCore.withFileLock(path) {
            guard let state = try await loadState(path) else { throw LifecycleError.responseMissing }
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
        let path = stateURL(deliveryId)
        let newlyRetained = try await SwiftNativePersistenceCore.withFileLock(path) { () async throws -> Bool? in
            guard var state = try await loadState(path) else { throw LifecycleError.responseMissing }
            try Self.requireDigest(state, requestDigest)
            guard !["let_go", "stopped"].contains(state.delivery?.status ?? "") else { return nil }
            guard state.delivery?.status != "completed" || delivery.status != "owed" else { return nil }
            guard state.phase != .settled || state.delivery != delivery else { return nil }
            let newlyRetained = state.phase != .settled && state.response != nil
            state.phase = delivery.status == "stopped" ? .stopped : .settled
            state.delivery = delivery
            state.ownerInstanceId = ownerInstanceId
            state.updatedAt = Self.nowISO()
            try await write(state, to: path)
            return newlyRetained
        }
        guard let newlyRetained else { return }
        try await SwiftNativePersistenceCore.withFileLock(compactionMarkerURL) {
            let counted = (try? JSONDecoder().decode(Int.self, from: Data(contentsOf: compactionMarkerURL)))
                .flatMap { (0..<Self.terminalResponseCompactionSlack).contains($0) ? $0 : nil }
            var retained = (counted ?? 0) + (newlyRetained ? 1 : 0)
            if counted == nil || retained >= Self.terminalResponseCompactionSlack {
                try await compactOldTerminalResponses()
                retained = 0
            }
            try await SwiftNativePersistenceCore.writeJSON(.int(Int64(retained)), to: compactionMarkerURL)
        }
    }
}
