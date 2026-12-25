import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SecurityCenter+ReceiptJSON.swift` | Consent evidence with one verdict, the standing and origin reasons, and any further grounds |

extension SecurityToolEnvelope {
    func toJSONValue() -> JSONValue {
        var row: [String: JSONValue] = [
            "id": .string(id),
            "created_at": .string(createdAt),
            "tool": .string(tool),
            "surface": .string(surface),
            "origin": .object(origin.toJSONValue(on: surface)),
            "origin_trusted": .bool(originTrusted),
            "origin_trust_reason": .string(originTrustReason),
            "capabilities": .array(capabilities.wireNames.map { .string($0) }),
            "risk": .string(risk),
            "autonomy_level": .string(autonomyLevel.rawValue),
            "full_mac_yolo_authority": .string(fullMacYoloAuthority.rawValue),
            "decision": .string(decision.rawValue),
            "input_preview": redactedInputPreview,
        ]
        row["reasons"] = .array(reasons.compactMap { reason -> JSONValue? in
            if reason.kind == .autonomy, reason.sentence == autonomyReason { return nil }
            if reason.kind == .origin, reason.sentence == originTrustReason { return nil }
            return .string(reason.persistedValue)
        })
        row["autonomy_reason"] = autonomyReason.map(JSONValue.string)
        row["remedy"] = remedy
        if let why { row["why"] = .string(why.rawValue) }
        if let overruled { row["overruled"] = .string(overruled.rawValue) }
        if let overruledStanding { row["overruled_standing"] = .string(overruledStanding) }
        if let card { row["card"] = .string(card) }
        if let cardUnavailable { row["card_unavailable"] = .bool(cardUnavailable) }
        return .object(row)
    }

    static func receiptDecision(in row: [String: JSONValue]) throws -> SecurityToolDecision {
        guard case .string(let verdict)? = row["decision"], let decision = SecurityToolDecision(rawValue: verdict) else {
            throw PersistenceCoreError.ioFailure("The receipt has an unrecognized security decision.")
        }
        if let value = row["full_mac_yolo_authority"], value.stringValue.flatMap(FullMacYoloAuthorityState.init(rawValue:)) == nil {
            throw PersistenceCoreError.ioFailure("The receipt has unreadable Full Mac authority evidence.")
        }
        let origin = row["origin"]?.objectValue
        if row["origin"] != nil, origin == nil {
            throw PersistenceCoreError.ioFailure("The receipt has an unreadable origin.")
        }
        if let value = origin?["command_signature_verified"], value.boolValue == nil {
            throw PersistenceCoreError.ioFailure("The receipt has unreadable command signature evidence.")
        }
        return decision
    }
}

extension SecurityOriginContext {
    func toJSONValue(on door: String) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        if surface != door { out["surface"] = .string(surface) }
        if let sessionId { out["session_id"] = .string(sessionId) }
        if let userId { out["user_id"] = .string(userId) }
        if let chatId { out["chat_id"] = .string(chatId) }
        if let deviceId { out["device_id"] = .string(deviceId) }
        if let source { out["source"] = .string(source) }
        if let isRemote { out["is_remote"] = .bool(isRemote) }
        if let signed = replay == nil ? commandSignatureVerified : replay?.senderSigned { out["command_signature_verified"] = .bool(signed) }
        if let replay {
            var fact: [String: JSONValue] = ["card": .string(replay.card)]
            if let door = replay.decidedAt { fact["decided_at"] = .string(door) }
            out["replay"] = .object(fact)
        }
        return out
    }
}
