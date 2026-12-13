import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SecurityCenter+ReceiptJSON.swift` | `SecurityToolEnvelope`: `toJSONValue` |

extension SecurityToolEnvelope {
    func toJSONValue() -> JSONValue {
        .object([
            "id": .string(id),
            "created_at": .string(createdAt),
            "tool": .string(tool),
            "surface": .string(surface),
            "origin": .object(origin.toJSONValue()),
            "origin_trusted": .bool(originTrusted),
            "origin_trust_reason": .string(originTrustReason),
            "capabilities": .array(capabilities.wireNames.map { .string($0) }),
            "risk": .string(risk),
            "autonomy_level": .string(autonomyLevel.rawValue),
            "autonomy_reason": autonomyReason.map(JSONValue.string) ?? .null,
            "full_mac_yolo_authority": .string(fullMacYoloAuthority.rawValue),
            "remedy": remedy ?? .null,
            "decision": .string(decision.rawValue),
            "allowed": .bool(allowed),
            "requires_approval": .bool(requiresApproval),
            "reasons": .array(reasons.map { .string($0.persistedValue) }),
            "input_preview": redactedInputPreview,
        ])
    }

    static func receiptAuthority(in row: [String: JSONValue]) throws -> (
        decision: SecurityToolDecision, fullMac: FullMacYoloAuthorityState?, signatureVerified: Bool?
    ) {
        guard case .string(let verdict)? = row["decision"], let decision = SecurityToolDecision(rawValue: verdict) else {
            throw PersistenceCoreError.ioFailure("The receipt has an unrecognized security decision.")
        }
        let fullMac: FullMacYoloAuthorityState?
        if let value = row["full_mac_yolo_authority"] {
            guard case .string(let state) = value, let authority = FullMacYoloAuthorityState(rawValue: state) else {
                throw PersistenceCoreError.ioFailure("The receipt has unreadable Full Mac authority evidence.")
            }
            fullMac = authority
        } else {
            fullMac = nil
        }
        let origin = row["origin"]?.objectValue
        if row["origin"] != nil, origin == nil {
            throw PersistenceCoreError.ioFailure("The receipt has an unreadable origin.")
        }
        let signatureVerified: Bool?
        if let value = origin?["command_signature_verified"] {
            guard case .bool(let verified) = value else {
                throw PersistenceCoreError.ioFailure("The receipt has unreadable command signature evidence.")
            }
            signatureVerified = verified
        } else {
            signatureVerified = nil
        }
        return (decision, fullMac, signatureVerified)
    }
}

extension SecurityOriginContext {
    func toJSONValue() -> [String: JSONValue] {
        var out: [String: JSONValue] = ["surface": .string(surface)]
        if let sessionId { out["session_id"] = .string(sessionId) }
        if let userId { out["user_id"] = .string(userId) }
        if let chatId { out["chat_id"] = .string(chatId) }
        if let deviceId { out["device_id"] = .string(deviceId) }
        if let source { out["source"] = .string(source) }
        if let isRemote { out["is_remote"] = .bool(isRemote) }
        if let commandSignatureVerified { out["command_signature_verified"] = .bool(commandSignatureVerified) }
        return out
    }
}
