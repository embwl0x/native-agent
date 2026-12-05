import Foundation
import NativeAgentShared
// Blueprint: | `iCloudBridge+Sending.swift` | Signed send and unresolved delivery tracking |

extension iCloudBridge {
    func sendChatMessage(
        id: String = UUID().uuidString,
        text: String,
        sessionID: String? = nil,
        correlationID: String? = nil,
        metadata: [String: String]? = nil,
        attachments: [MultimodalAttachment] = [],
        preparedMessage: BridgeMessage? = nil,
        expectedPairing: String? = nil,
        onPrepared: ((BridgeMessage) async throws -> Void)? = nil
    ) async throws -> BridgeMessage {
        let unsigned = BridgeMessage.make(
            id: id,
            sender: "ios",
            text: text,
            sessionID: sessionID,
            correlationID: correlationID,
            metadata: metadata,
            attachments: attachments.isEmpty ? nil : attachments
        )
        guard let secret = pairingStore?.iCloudPairingSecret else {
            throw BridgeError.missingPairingSecret
        }
        if let expectedPairing, AgentNameCache.fingerprint(secret) != expectedPairing {
            throw SyncError.sendFailed("This saved message belongs to another pairing. Submit a new message to send it here.")
        }
        guard pairingStore?.isRepairingConnection != true else {
            throw SyncError.busy("Connection repair is in progress.")
        }
        let generation = setupGeneration
        let msg = try await Task.detached(priority: .userInitiated) {
        if let preparedMessage {
            if preparedMessage.verifySignature(secret: secret) {
                return preparedMessage
            }
            throw SyncError.sendFailed("The retained message does not verify for this pairing. Submit a new message to send it here.")
        } else {
            return try unsigned.signed(with: secret)
        }
        }.value
        guard generation == setupGeneration, secret == pairingStore?.iCloudPairingSecret else {
            throw BridgeError.missingPairingSecret
        }
        try await onPrepared?(msg)
        guard generation == setupGeneration, secret == pairingStore?.iCloudPairingSecret else {
            throw BridgeError.missingPairingSecret
        }

        // Keep signed envelopes intact inline or in encrypted CKAsset when audio/size exceeds the inline budget.
        if let ck = deviceTransport {
            deliveryPairingDidChange()
            guard deliveryPairingMatches(secret) else {
                throw SyncError.persistence("Pending Mac deliveries could not be restored for this pairing.")
            }
            let recordName = msg.metadata?[NAChatMessageCodec.recordIDMetadataKey] ?? msg.id
            unacceptedDeliveries[recordName] = msg.metadata?["actionId"] ?? msg.id
            persistUnacceptedDeliveries()
            do {
                try await ck.send(msg)
            } catch {
                if !(error is DeviceSyncSendOutcomeUnknown) {
                    unacceptedDeliveries.removeValue(forKey: recordName)
                    persistUnacceptedDeliveries()
                }
                if case .account(let failure) = error as? DeviceSyncError { recordAccountFailure(failure) }
                throw error
            }
            lastSyncAt = Date()
            syncStatus = "Sending via CloudKit"
            onTransportSucceeded?()
            return msg
        }

        throw BridgeError.containerUnavailable
    }

    func sendActionEnvelope(_ data: Data, actionID: String) async throws {
        guard deviceTransport != nil,
              let text = String(data: data, encoding: .utf8) else {
            throw BridgeError.containerUnavailable
        }
        _ = try await sendChatMessage(
            text: text,
            metadata: [
                "kind": "icloud_action",
                "actionId": actionID,
            ]
        )
    }
}
