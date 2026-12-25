import AppKit
import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
import PersistenceCore
// Blueprint: | `MacSyncEngine+Security.swift` | Pairing verification gates signing; signed responses settle ledger outcomes. |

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

    func actionResponse(_ response: [String: String], for action: InboxAction) throws -> [String: String] {
        var body = response
        body["result_class"] = InboxAction.responseResultClass(response)
        body["msgId"] = action.msgId
        body["transactionId"] = action.transactionId ?? action.msgId
        body["action"] = action.action
        return try signedResponse(body, secret: pairingSecret())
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

    func inboxActionFreshnessError(_ action: InboxAction) -> String? {
        NativeTimestampFormat.parseISO8601FractionalFirst(action.createdAt) == nil ? "invalid timestamp: \(action.createdAt)" : nil
    }

}
