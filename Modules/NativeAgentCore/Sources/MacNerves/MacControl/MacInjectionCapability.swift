import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacInjectionCapability.swift` | Expiring, body-bound single-use Mac injection authority |

public struct MacInjectionCapability: Sendable, Equatable {
    public let approvalID: String
    public let action: String
    public let bodyDigest: String
    public let issuedAt: Date
    public let ttlSeconds: Double
    public let nonce: String

    private init(
        approvalID: String,
        action: String,
        bodyDigest: String,
        issuedAt: Date,
        ttlSeconds: Double,
        nonce: String
    ) {
        self.approvalID = approvalID
        self.action = action
        self.bodyDigest = bodyDigest
        self.issuedAt = issuedAt
        self.ttlSeconds = ttlSeconds
        self.nonce = nonce
    }

    public static let defaultTTLSeconds: Double = 120

    public static func mint(
        approvalID: String,
        action: String,
        body: [String: JSONValue],
        now: Date = Date(),
        ttlSeconds: Double = MacInjectionCapability.defaultTTLSeconds
    ) -> MacInjectionCapability? {
        let trimmedApproval = approvalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApproval.isEmpty else { return nil }
        let normalizedAction = Self.normalizedAction(action)
        guard macControlAccessibilityInjectionActions.contains(normalizedAction) else { return nil }
        guard let digest = Self.bodyDigest(action: normalizedAction, body: body) else { return nil }
        return MacInjectionCapability(
            approvalID: trimmedApproval,
            action: normalizedAction,
            bodyDigest: digest,
            issuedAt: now,
            ttlSeconds: ttlSeconds,
            nonce: UUID().uuidString
        )
    }

    public enum AuthorizationFailure: String, Sendable, Equatable {
        case actionMismatch = "capability_action_mismatch"
        case bodyMismatch = "capability_body_mismatch"
        case expired = "capability_expired"
        case alreadyUsed = "capability_already_used"
        case digestUnavailable = "capability_digest_unavailable"
    }

    public func authorizationFailure(
        action rawAction: String,
        body: [String: JSONValue],
        now: Date
    ) -> AuthorizationFailure? {
        let normalized = Self.normalizedAction(rawAction)
        guard normalized == action else { return .actionMismatch }
        guard now.timeIntervalSince(issuedAt) <= ttlSeconds,
              now.timeIntervalSince(issuedAt) >= -5 else { return .expired }
        guard let digest = Self.bodyDigest(action: normalized, body: body) else {
            return .digestUnavailable
        }
        guard digest == bodyDigest else { return .bodyMismatch }
        return nil
    }

    static func normalizedAction(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public static func bodyDigest(action: String, body: [String: JSONValue]) -> String? {
        var canonicalBody: [String: JSONValue] = [:]
        for (key, value) in body {
            if key.hasPrefix("__") { continue }
            if key == "operationId" || key == "operation_id" || key == "trigger" { continue }
            canonicalBody[key] = value
        }
        let envelope = JSONValue.object([
            "action": .string(normalizedAction(action)),
            "body": .object(canonicalBody),
        ])
        guard let data = try? envelope.serializedData(pretty: false) else { return nil }
        return SHA256Hex.of(data)
    }
}
