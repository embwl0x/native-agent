import Foundation
import CryptoKit
// Blueprint: | `BridgeMessage.swift` | Signed device envelope, exact reply correlation and inner HMAC; what the user typed (`text`) and what they shared from another app (`handed`) are two signed fields, and a share says it is one (`isShare`) in the signed metadata |


public struct BridgeMessage: Codable, Identifiable, Sendable, Equatable {
    public static let notificationPairingKey = "notificationPairingFingerprint"
    public static let shownRequestKey = "shownRequest"
    public static let shareKey = "share"
    public var isShare: Bool { metadata?[Self.shareKey] == "true" }

    public static func pairingFingerprint(_ secret: Data?) -> String? {
        guard let secret, !secret.isEmpty else { return nil }
        return SHA256Hex.encode(SHA256.hash(data: secret).prefix(8))
    }

    public let id: String
    public let sender: String
    public let timestamp: Date
    public let text: String
    public let handed: String?
    public let sessionID: String?
    public let correlationID: String?
    public let metadata: [String: String]?
    public let attachments: [MultimodalAttachment]?
    public var signature: String?

    public static func make(
        id: String = UUID().uuidString,
        sender: String,
        text: String,
        handed: String? = nil,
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
            handed: handed,
            sessionID: sessionID,
            correlationID: correlationID,
            metadata: metadata,
            attachments: attachments,
            signature: nil
        )
    }

    public func carrying(_ files: [MultimodalAttachment]?) -> BridgeMessage {
        BridgeMessage(id: id, sender: sender, timestamp: timestamp, text: text, handed: handed, sessionID: sessionID,
                      correlationID: correlationID, metadata: metadata, attachments: files, signature: signature)
    }

    public func canonicalBodyForSigning() throws -> Data {
        var body: [String: Any] = [
            "id":        id,
            "sender":    sender,
            "timestamp": NativeTimestampFormat.plainZulu(timestamp),
            "text":      text,
        ]
        if let handed { body["handed"] = handed }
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
        return SHA256Hex.encode(Data(mac))
    }

    public static func innerActionCanonicalBody(_ data: Data) throws -> Data {
        guard var body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DeviceSyncError.underlying(message: "inner action envelope must be a JSON object")
        }
        body.removeValue(forKey: "signature")
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    public static func innerActionSignatureError(data: Data, signature sig: String, secret: () throws -> Data) -> String? {
        if case .rejected(let reason) = verifyInnerAction(data: data, signature: sig, secret: secret) { return reason }
        return nil
    }

    public enum InnerActionVerification: Sendable {
        case verified(Data)
        case rejected(String)
    }

    public static func verifyInnerAction(data: Data, signature: String?, secret: () throws -> Data) -> InnerActionVerification {
        guard let sig = signature else { return .rejected("missing signature") }
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        if sig.count != 64 || sig.unicodeScalars.contains(where: { !hexChars.contains($0) }) {
            return .rejected("signature wrong format (expected 64 hex chars, got \(sig.count) chars)")
        }

        guard let canonical = try? innerActionCanonicalBody(data) else {
            return .rejected("cannot canonicalize JSON for HMAC")
        }
        let expected: String
        do {
            expected = BridgeMessage.hmacHex(of: canonical, secret: try secret())
        } catch {
            return .rejected("pairing secret unavailable: \(error.localizedDescription)")
        }
        let sigLower = sig.lowercased()
        if !SecretComparison.equal(sigLower, expected) {
            return .rejected("HMAC mismatch — possible tampering or wrong pairing secret")
        }
        return .verified(canonical)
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
            return SecretComparison.equal(sig, expected)
        } catch {
            return false
        }
    }
}
