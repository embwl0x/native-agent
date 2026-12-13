import AppKit
import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
import PersistenceCore
// Blueprint: | `MacSyncEngine+Security.swift` | Pairing verification gates signing; bounded signed responses settle ledger outcomes. |

extension MacSyncEngine {
    func pairingSecret() throws -> Data {
        guard !pairingSecretRotationInProgress else {
            throw NSError(
                domain: "MacSyncEngine.Security",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "pairing key rotation is in progress"]
            )
        }
        if let s = _pairingSecret { return s }
        let s = try sync.bridge.pairingPublicationOwed
            ? PairingSecret.requireExistingSecret() : PairingSecret.loadOrGenerateSecret()
        _pairingSecret = s
        return s
    }

    public func beginPairingSecretRotation() {
        pairingSecretRotation = .writing
        _pairingSecret = nil
    }

    public func awaitPairingSecretVerification() {
        pairingSecretRotation = .awaitingVerification
    }

    public func finishPairingSecretRotation(with persistedSecret: Data?) async {
        _pairingSecret = persistedSecret
        pairingSecretRotation = nil
    }

    func actionResponse(_ response: [String: String], for action: InboxAction, secret: Data) throws -> [String: String] {
        var body = response
        body["result_class"] = InboxAction.responseResultClass(response)
        body["msgId"] = action.msgId
        body["transactionId"] = action.transactionId ?? action.msgId
        body["action"] = action.action
        return try signedResponse(body, secret: secret)
    }

    func deliverableActionResponse(_ response: [String: String], for action: InboxAction) throws -> [String: String] {
        let secret = try pairingSecret()
        let signed = try actionResponse(response, for: action, secret: secret)
        let message = try sync.bridge.cloudKitActionResponseMessage(signed, correlationID: action.msgId, secret: secret)
        do {
            _ = try NAChatMessageCodec.encode(message)
            return signed
        } catch DeviceSyncError.payloadTooLarge {
            var terminal: [String: String]
            if action.action == "faceAction", let encoded = response["outcome"] {
                let outcome = try JSONDecoder().decode(FaceActOutcome.self, from: Data(encoded.utf8))
                func boundedText(_ text: String, limit: Int) -> String {
                    guard text.utf8.count > limit else { return text }
                    return String(decoding: text.utf8.prefix(limit), as: UTF8.self) + "…"
                }
                let failure = outcome.failure.map {
                    WireFailure(code: boundedText($0.code, limit: 128), message: boundedText($0.message, limit: 2048),
                        cause: $0.cause.map { boundedText($0, limit: 2048) }, effects: $0.effects)
                }
                let words = outcome.words.map { boundedText($0, limit: 2048) }
                let boundedOutcome = FaceActOutcome(words: words, failure: failure,
                    effects: outcome.effects, accepted: outcome.accepted)
                terminal = [
                    "outcome": String(decoding: try JSONEncoder().encode(boundedOutcome), as: UTF8.self),
                    "result_class": InboxAction.responseResultClass(response),
                    "readback": "too_large",
                ]
                terminal["message"] = failure?.message ?? words
                for key in ["status", "ok", "effects"] { terminal[key] = response[key] }
            } else {
                terminal = ["status": "error", "ok": "false", "code": "action_readback_too_large",
                    "message": """
                        The Mac processed this action, but its readback exceeds the delivery limit. Refresh the page to read its current state. Do not \
                        repeat the action.
                        """]
                for key in [
                    "approvalId",
                    "resolvedProposalId",
                    "memoryId",
                    "inboxItemId",
                    "decisionAccepted",
                    "decisionStatus",
                    "approvalReadbackRevision",
                    "inboxReadbackRevision",
                    "memoryReadbackRevision"] {
                    terminal[key] = response[key].map { String($0.prefix(512)) }
                }
                terminal["effectStatus"] = response["status"].map { String($0.prefix(80)) }
            }
            let bounded = try actionResponse(terminal, for: action, secret: secret)
            _ = try NAChatMessageCodec.encode(sync.bridge.cloudKitActionResponseMessage(bounded, correlationID: action.msgId, secret: secret))
            return bounded
        }
    }

    func signedResponse(_ response: [String: String], secret: Data) throws -> [String: String] {
        var body = response
        body.removeValue(forKey: "signature")
        guard let canonical = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
            throw NSError(
                domain: "MacSyncEngine.Security",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "response could not be canonicalized"]
            )
        }
        body["signature"] = BridgeMessage.hmacHex(of: canonical, secret: secret)
        return body
    }

    func authenticateInboxResponse(_ response: [String: String]) -> Bool {
        guard let signature = response["signature"],
              let expected = try? signedResponse(response, secret: pairingSecret())["signature"] else { return false }
        return BridgeMessage.constantTimeEqual(signature.lowercased(), expected)
    }

    func inboxActionFreshnessError(_ action: InboxAction) -> String? {
        NativeTimestampFormat.parseISO8601FractionalFirst(action.createdAt) == nil ? "invalid timestamp: \(action.createdAt)" : nil
    }

}
