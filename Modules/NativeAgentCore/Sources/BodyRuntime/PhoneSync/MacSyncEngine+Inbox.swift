import CommonCrypto
import CryptoKit
import AppKit
import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
import PersistenceCore
// Blueprint: | `MacSyncEngine+Inbox.swift` | CloudKit actions use ledger admission, replay, recovery and settlement. |

extension MacSyncEngine {

    private func inboxTransactionDecision(
        _ action: InboxAction, transactionId: String, digest: String?, envelopeFreshnessError: String? = nil
    ) async -> (record: ICloudTransactionRecord?, executed: Bool,
                refusal: (code: String, message: String)?, freshnessError: String?) {
        let lookup = await readTransaction(id: transactionId)
        let processed = processedMsgIds.contains(action.msgId)
        var prior: ICloudTransactionRecord?
        var refusal: (code: String, message: String)?
        switch lookup {
        case .absent:
            if processed {
                refusal = ("unknown_outcome", "Mac no longer has a verified result for this command, so it was not run again.")
            }
        case .unreadable:
            refusal = ("unknown_outcome", "Mac could not read the durable record for this command, so it was not run again.")
        case .present(let record):
            if Self.inboxLedgerRow(record, matchesMsgId: action.msgId, digest: digest, action: action.action),
               !processed || Self.inboxActionDidExecute(record.state) {
                prior = record
            } else {
                refusal = (
                    "transaction_id_collision",
                    """
                        This command carries a transaction id that already belongs to a different command, so it was refused rather than answered with that \
                        command's result.
                        """)
            }
        }
        let executed = prior.map { Self.inboxActionDidExecute($0.state) } ?? false
        return (prior, executed, refusal,
                refusal == nil && !executed ? inboxActionFreshnessError(action) ?? envelopeFreshnessError : nil)
    }

    private func replayInboxResponse(
        _ action: InboxAction, record: ICloudTransactionRecord?, refusal: (code: String, message: String)?
    ) throws -> [String: String] {
        var rejection = refusal
        if rejection == nil, let response = record?.response {
            if action.action == "pairDevice", response["ok"] == "true",
               response[NAPairingConfirmation.acceptanceField]?.isEmpty != false {
                rejection = ("unknown_outcome", "The Mac has no verified acceptance for this pairing request. Choose Connect to check pairing.")
            } else {
                return response
            }
        }
        let body = ["status": "error", "ok": "false",
                    "code": rejection?.code ?? "unknown_outcome",
                    "message": rejection?.message ?? (record?.state == "completed"
                        ? "Mac did this already, and its answer is no longer kept, so it was not done again."
                        : "Mac could not confirm whether this command completed, so it was not retried automatically."),
                    "msgId": action.msgId, "transactionId": action.transactionId ?? action.msgId, "action": action.action]
        return try signedResponse(body, secret: pairingSecret())
    }

    private func reserveAndRunInboxAction(
        _ action: InboxAction, transactionId: String, digest: String?, generation: UInt64
    ) async -> (reserved: Bool, response: [String: String]?)? {
        guard isActive, generation == snapshotLifecycleGeneration else { return nil }
        guard await writeTransaction(id: transactionId, action: action.action, state: "running",
                                     attempts: 1, msgId: action.msgId, actionDigest: digest) else {
            guard isActive, generation == snapshotLifecycleGeneration else { return nil }
            return (false, nil)
        }
        guard isActive, generation == snapshotLifecycleGeneration else {
            await writeTransaction(id: transactionId, action: action.action, state: "received", onlyFrom: "running")
            return nil
        }
        let body = await dispatchAction(action)
        do { return (true, try actionResponse(body, for: action)) }
        catch {
            if generation == snapshotLifecycleGeneration { syncError = "Action response failed for \(action.msgId): \(error.localizedDescription)" }
            return (true, nil)
        }
    }

    private func settleInboxAction(_ action: InboxAction, transactionId: String, response: [String: String]) async -> Bool {
        await writeTransaction(id: transactionId, action: action.action, state: InboxAction.responseTransactionState(response),
                               attempts: 1, error: response["message"], response: response)
    }

    func processCloudKitActionMessage(_ message: BridgeMessage) async -> Bool {
        guard isActive else { return false }
        let generation = snapshotLifecycleGeneration
        let actionStateRoot = PersistenceCore.defaultDataRoot()
        guard message.sender == "ios" else {
            return true
        }
        guard message.metadata?["kind"] == "icloud_action",
              let declaredID = message.metadata?["actionId"],
              let data = message.text.data(using: .utf8) else {
            return true
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let action = try? decoder.decode(InboxAction.self, from: data),
              let ids = InboxActionFileBoundary.validatedIDs(for: action),
              ids.messageID == declaredID else {
            return true
        }
        if let handled = await authenticateCloudKitAction(action, data: data, message: message, generation: generation) {
            return handled
        }
        return await processAuthenticatedCloudKitAction(
            action, ids: ids, data: data, message: message, generation: generation, actionStateRoot: actionStateRoot
        )
    }

    private func authenticateCloudKitAction(
        _ action: InboxAction, data: Data, message: BridgeMessage, generation: UInt64
    ) async -> Bool? {
        let authenticationError: String?
        if let signature = action.signature {
            authenticationError = BridgeMessage.innerActionSignatureError(data: data, signature: signature, secret: pairingSecret)
        } else {
            authenticationError = "missing signature"
        }
        guard isActive, generation == snapshotLifecycleGeneration else { return false }
        if let authenticationError {
            if authenticationError.contains("pairing secret unavailable") {
                syncError = "Rejected CloudKit action: \(authenticationError)"
                return false
            }
            nativeLog("[MacSyncEngine] phone action %@ was not taken: %@", message.id, authenticationError)
            return true
        }
        return nil
    }

    private func processAuthenticatedCloudKitAction(
        _ action: InboxAction, ids: ValidatedInboxActionIDs, data: Data, message: BridgeMessage,
        generation: UInt64, actionStateRoot: URL
    ) async -> Bool {
        guard isActive, generation == snapshotLifecycleGeneration else { return false }

        let transactionId = ids.transactionID
        let actionDigest = Self.inboxActionDigest(envelope: data)
        let envelopeAge = Date().timeIntervalSince(message.timestamp)
        let envelopeFreshnessError: String? = envelopeAge > 24 * 60 * 60
            ? "message too old: \(Int(envelopeAge))s"
            : (envelopeAge < -15 * 60 ? "timestamp is too far in the future: \(Int(-envelopeAge))s" : nil)
        let decision = await inboxTransactionDecision(action, transactionId: transactionId,
                                                      digest: actionDigest, envelopeFreshnessError: envelopeFreshnessError)
        guard isActive, generation == snapshotLifecycleGeneration else { return false }
        let priorTransaction = decision.record
        let alreadyExecuted = decision.executed
        let freshnessError = decision.freshnessError
        let refusal = decision.refusal

        if processedMsgIds.contains(action.msgId), alreadyExecuted {
            guard let response = try? replayInboxResponse(action, record: priorTransaction, refusal: nil) else { return false }
            guard await iCloudBridge.appendInboundActionSuccessReceipt(messageID: action.msgId,
                action: action.action, transport: "cloudkit", dataRoot: actionStateRoot) else {
                syncError = "Retained action inbound receipt remains owed for \(action.msgId)."
                return false
            }
            do {
                try await sync.bridge.sendCloudKitActionResponse(response, correlationID: action.msgId)
                return true
            } catch {
                syncError = "Could not resend CloudKit action response \(action.msgId): \(error.localizedDescription)"
                return false
            }
        }

        if let refusal {
            guard let signed = try? replayInboxResponse(action, record: nil, refusal: refusal) else {
                syncError = "Pairing secret unavailable; CloudKit action \(action.msgId) remains unacknowledged."
                return false
            }
            do {
                try await sync.bridge.sendCloudKitActionResponse(signed, correlationID: action.msgId)
                return true
            } catch {
                syncError = "Could not send CloudKit action refusal \(action.msgId): \(error.localizedDescription)"
                return false
            }
        }

        return await settleCloudKitAction(
            action, transactionId: transactionId, actionDigest: actionDigest, generation: generation,
            actionStateRoot: actionStateRoot,
            alreadyExecuted: alreadyExecuted, priorTransaction: priorTransaction, freshnessError: freshnessError
        )
    }

    private func settleCloudKitAction(
        _ action: InboxAction, transactionId: String, actionDigest: String?, generation: UInt64,
        actionStateRoot: URL, alreadyExecuted: Bool,
        priorTransaction: ICloudTransactionRecord?, freshnessError: String?
    ) async -> Bool {
        let response: [String: String]
        if alreadyExecuted, let priorTransaction {
            guard let retained = try? replayInboxResponse(action, record: priorTransaction, refusal: nil) else {
                syncError = "Pairing secret unavailable; CloudKit action \(action.msgId) remains unacknowledged."
                return false
            }
            response = retained
            if priorTransaction.response == nil {
                await writeTransaction(id: transactionId, action: action.action,
                    state: priorTransaction.state == "completed" ? "completed" : "unknown",
                    attempts: 1, error: response["message"], response: response, onlyFrom: priorTransaction.state)
            }
        } else if let validationError = freshnessError {
            guard let signed = try? signedResponse([
                "status": "error",
                "ok": "false",
                "code": validationError.hasPrefix("message too old:") ? "expired_before_execution" : "invalid_action",
                "message": validationError,
                "msgId": action.msgId,
                "transactionId": transactionId,
                "action": action.action,
            ], secret: pairingSecret()) else {
                syncError = "Pairing secret unavailable; CloudKit action \(action.msgId) remains unacknowledged."
                return false
            }
            do {
                try await sync.bridge.sendCloudKitActionResponse(signed, correlationID: action.msgId)
                return true
            } catch {
                syncError = "Could not send stale CloudKit action refusal \(action.msgId): \(error.localizedDescription)"
                return false
            }
        } else {
            if let peerCreatedAt = NativeTimestampFormat.parsePlainISO8601(action.createdAt) {
                let current = await sync.bridge.recordPhoneContact(
                    eventID: action.msgId, channel: .inboxAction, peerCreatedAt: peerCreatedAt
                ) { [self] in
                    isActive && generation == snapshotLifecycleGeneration
                }
                guard current else { return false }
            }
            guard let execution = await reserveAndRunInboxAction(action, transactionId: transactionId,
                digest: actionDigest, generation: generation) else { return false }
            guard execution.reserved else {
                syncError = "Could not reserve CloudKit action \(action.msgId) durably; it was not run and remains unacknowledged."
                return false
            }
            guard let signed = execution.response else {
                return false
            }
            response = signed
            guard await settleInboxAction(action, transactionId: transactionId, response: response) else {
                if generation == snapshotLifecycleGeneration {
                    syncError = "Could not save the result of \(action.msgId); action will not be acknowledged."
                }
                return false
            }
        }

        return await deliverCloudKitActionResponse(
            response, action: action,
            actionStateRoot: actionStateRoot, generation: generation
        )
    }

    private func deliverCloudKitActionResponse(
        _ response: [String: String], action: InboxAction,
        actionStateRoot: URL, generation: UInt64
    ) async -> Bool {
        guard await iCloudBridge.appendInboundActionSuccessReceipt(
            messageID: action.msgId, action: action.action, transport: "cloudkit", dataRoot: actionStateRoot
        ) else {
            syncError = "Action result is retained; its inbound receipt remains owed for \(action.msgId)."
            return false
        }
        recordProcessed(action.msgId)
        let processedSaved = await saveProcessedIds()
        let commit = await sync.storage.perform {
            Self.commitCompletionBookkeeping(dataRoot: actionStateRoot, msgId: action.msgId,
                processedSaved: processedSaved)
        }
        if !commit.clean, generation == snapshotLifecycleGeneration { syncError = commit.syncError }

        guard isActive, generation == snapshotLifecycleGeneration else { return false }
        do {
            try await sync.bridge.sendCloudKitActionResponse(response, correlationID: action.msgId)
            guard isActive, generation == snapshotLifecycleGeneration else { return false }
            if !["faceRead", MadeFileRequest.action, "workActivityState"].contains(action.action) {
                await writeSnapshots(forceHeavy: true)
            }
            guard isActive, generation == snapshotLifecycleGeneration else { return false }
            return true
        } catch {
            guard isActive, generation == snapshotLifecycleGeneration else { return false }
            syncError = "CloudKit action completed but its response is waiting to resend: \(error.localizedDescription)"
            return false
        }
    }

    private func dispatchAction(_ action: InboxAction) async -> [String: String] {
        let router = MacSyncActionRouter(
            sync: sync,
            cancelChatTask: { [weak self] sessionId, runIDs in
                self?.cancelActiveChatTask(for: sessionId, runIDs: runIDs) ?? .noActiveTask
            }
        )
        return await router.dispatch(action)
    }
}
