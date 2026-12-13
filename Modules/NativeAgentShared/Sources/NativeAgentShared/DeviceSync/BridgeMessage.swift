import Foundation
import CryptoKit
// Blueprint: | `BridgeMessage.swift` | Signed device envelope, exact reply correlation and inner HMAC |


public struct BridgeMessage: Codable, Identifiable, Sendable, Equatable {
    public static let notificationPairingKey = "notificationPairingFingerprint"

    public static func pairingFingerprint(_ secret: Data?) -> String? {
        guard let secret, !secret.isEmpty else { return nil }
        return SHA256.hash(data: secret).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public let id: String
    public let sender: String
    public let timestamp: Date
    public let text: String
    public let sessionID: String?
    public let correlationID: String?
    public let metadata: [String: String]?
    public let attachments: [MultimodalAttachment]?
    public var signature: String?

    public static func make(
        id: String = UUID().uuidString,
        sender: String,
        text: String,
        sessionID: String? = nil,
        correlationID: String? = nil,
        metadata: [String: String]? = nil,
        attachments: [MultimodalAttachment]? = nil,
        timestamp: Date = Date()
    ) -> BridgeMessage {
        BridgeMessage(
            id: id,
            sender: sender,
            timestamp: Date(timeIntervalSinceReferenceDate: timestamp.timeIntervalSinceReferenceDate.rounded(.down)),
            text: text,
            sessionID: sessionID,
            correlationID: correlationID,
            metadata: metadata,
            attachments: attachments,
            signature: nil
        )
    }

    public func canonicalBodyForSigning() throws -> Data {
        var body: [String: Any] = [
            "id":        id,
            "sender":    sender,
            "timestamp": ISO8601DateFormatter().string(from: timestamp),
            "text":      text,
        ]
        if let sessionID { body["sessionID"] = sessionID }
        if let correlationID { body["correlationID"] = correlationID }
        if let metadata, !metadata.isEmpty { body["metadata"] = metadata }
        if let attachments, !attachments.isEmpty {
            body["attachments"] = try attachments.map { attachment in
                var item: [String: Any] = [
                    "id": attachment.id,
                    "type": attachment.type,
                    "base64": attachment.base64,
                    "mime": attachment.mime,
                    "byteSize": attachment.byteSize,
                ]
                if let name = attachment.name, !name.isEmpty {
                    item["name"] = name
                }
                if let path = attachment.path, !path.isEmpty {
                    item["path"] = path
                }
                if let utterance = attachment.utterance {
                    item["utterance"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(utterance))
                }
                return item
            }
        }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    public static func hmacHex(of canonical: Data, secret: Data) -> String {
        let key = SymmetricKey(data: secret)
        let mac = HMAC<SHA256>.authenticationCode(for: canonical, using: key)
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    public static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8), bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in aBytes.indices { diff |= aBytes[i] ^ bBytes[i] }
        return diff == 0
    }

    public static func innerActionCanonicalBody(_ data: Data) throws -> Data {
        guard var body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DeviceSyncError.underlying(message: "inner action envelope must be a JSON object")
        }
        body.removeValue(forKey: "signature")
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    public static func innerActionSignatureError(data: Data, signature sig: String, secret: () throws -> Data) -> String? {
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        if sig.count != 64 || sig.unicodeScalars.contains(where: { !hexChars.contains($0) }) {
            return "signature wrong format (expected 64 hex chars, got \(sig.count) chars)"
        }

        guard let canonical = try? innerActionCanonicalBody(data) else {
            return "cannot canonicalize JSON for HMAC"
        }
        let expected: String
        do {
            expected = BridgeMessage.hmacHex(of: canonical, secret: try secret())
        } catch {
            return "pairing secret unavailable: \(error.localizedDescription)"
        }
        let sigLower = sig.lowercased()
        if !constantTimeEqual(sigLower, expected) {
            return "HMAC mismatch — possible tampering or wrong pairing secret"
        }
        return nil
    }

    public func signed(with secret: Data) throws -> BridgeMessage {
        let canonical = try canonicalBodyForSigning()
        var out = self
        out.signature = Self.hmacHex(of: canonical, secret: secret)
        return out
    }

    public func verifySignature(secret: Data) -> Bool {
        guard let sig = signature else { return false }
        do {
            let canonical = try canonicalBodyForSigning()
            let expected = Self.hmacHex(of: canonical, secret: secret)
            return Self.constantTimeEqual(sig, expected)
        } catch {
            return false
        }
    }

    public var unsignedResyncHintFailure: String? {
        let requiredKeys: Set<String> = [
            "kind",
            "rejectedMessageId",
            "publishedAt",
            "pairing_secret_version",
            "targetSourceKey",
        ]
        guard signature == nil else { return "signature" }
        guard sender == "mac" else { return "sender" }
        guard text == "signature_invalid_resync" else { return "text" }
        guard sessionID == nil else { return "sessionID" }
        guard attachments?.isEmpty != false else { return "attachments" }
        guard let metadata else { return "metadata" }
        guard Set(metadata.keys) == requiredKeys else { return "metadata.keys" }
        guard metadata["kind"] == "signature_invalid_resync" else { return "metadata.kind" }
        guard metadata["rejectedMessageId"] == (correlationID ?? "") else { return "rejectedMessageId/correlationID" }
        guard metadata["targetSourceKey"]?.isEmpty == false else { return "targetSourceKey" }
        guard let versionText = metadata["pairing_secret_version"],
              let version = Int(versionText), version >= 0 else { return "pairing_secret_version" }
        return nil
    }
}
