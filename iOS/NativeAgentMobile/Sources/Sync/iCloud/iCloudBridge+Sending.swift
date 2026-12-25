import Foundation
import NativeAgentShared
// Blueprint: | `iCloudBridge+Sending.swift` | Signing what this phone sends: the user's words go into the conversation itself, everything else as a letter |

extension iCloudBridge {
    func sendChatMessage(
        id: String = UUID().uuidString,
        text: String,
        handed: String? = nil,
        sessionID: String? = nil,
        correlationID: String? = nil,
        metadata: [String: String]? = nil,
        attachments: [MultimodalAttachment] = [],
        preparedMessage: BridgeMessage? = nil,
        expectedPairing: String? = nil,
        during: ZoneMessage.During = .waits,
        pressed: Date = Date(),
        progress: (@Sendable (Double) -> Void)? = nil,
        onPrepared: ((BridgeMessage) async throws -> Void)? = nil
    ) async throws -> BridgeMessage {
        let unsigned = BridgeMessage.make(
            id: id,
            sender: "ios",
            text: text,
            handed: handed,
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
            guard let preparedMessage else { return try unsigned.signed(with: secret) }
            guard preparedMessage.verifySignature(secret: secret) else {
                throw SyncError.sendFailed("The retained message does not verify for this pairing. Submit a new message to send it here.")
            }
            guard preparedMessage.sessionID == nil, let sessionID else { return preparedMessage }
            return try BridgeMessage.make(
                id: preparedMessage.id, sender: "ios", text: preparedMessage.text, handed: preparedMessage.handed, sessionID: sessionID,
                correlationID: preparedMessage.correlationID, metadata: preparedMessage.metadata,
                attachments: preparedMessage.attachments).signed(with: secret)
        }.value
        try holdsConnection(generation, secret: secret)
        try await onPrepared?(msg)
        try holdsConnection(generation, secret: secret)

        do {
            if msg.metadata?["kind"] == nil {
                try await PhoneHand.shared.say(msg, during: during, pressed: pressed, progress: progress)
            } else {
                try await PhoneHand.shared.carry(msg)
            }
        } catch {
            if case .account(let failure) = error as? DeviceSyncError { recordAccountFailure(failure) }
            throw error
        }
        syncDidSucceed()
        onTransportSucceeded?()
        return msg
    }

    private func holdsConnection(_ generation: Int, secret: Data) throws {
        guard secret == pairingStore?.iCloudPairingSecret else { throw BridgeError.missingPairingSecret }
        guard generation == setupGeneration else {
            throw DeviceSyncError.transient(message: "The connection restarted before this was sent.")
        }
    }

    func tellKnown(_ words: [KnownWord], pairing: String?) async {
        do { _ = try await sendChatMessage(text: KnownWord.letter(words), metadata: ["kind": KnownWord.messageKind], expectedPairing: pairing) }
        catch { NSLog("[iCloudBridge] the Mac was not told what was opened here: %@", error.localizedDescription) }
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
