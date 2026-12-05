import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ConnectorHealthDecay.swift` | Connector proof freshness and receipt-backed health decay. |

public enum ConnectorHealthDecay {
    public static let provenWindow: TimeInterval = 7 * 24 * 60 * 60

    public enum Verification: String, Sendable, Equatable {
        case fresh
        case stale
        case configured
    }

    public static let unverifiedHealth = "unverified"

    public static let configuredAuth = "configured"

    /// Only credential-backed runtime receipts may stamp proof; saved registry bytes cannot grant it.
    public static let proofSourceKey = "healthProofSource"

    public static let credentialProofSource = "credential"

    public static func verification(
        lastSuccessAt: Date?,
        now: Date,
        window: TimeInterval = provenWindow
    ) -> Verification {
        guard let lastSuccessAt else { return .configured }
        // Future timestamps still prove a call happened; clock skew must not imply decay.
        return now.timeIntervalSince(lastSuccessAt) <= window ? .fresh : .stale
    }

    public static func apply(
        to row: [String: JSONValue],
        outcome: (at: Date, succeeded: Bool, authorizationFailed: Bool)?,
        now: Date,
        window: TimeInterval = provenWindow
    ) -> [String: JSONValue] {
        guard row[proofSourceKey]?.trimmedString?.lowercased() == credentialProofSource
        else { return row }
        var out = row
        out["authState"] = .string(configuredAuth)
        if let outcome, !outcome.succeeded {
            if outcome.authorizationFailed { out["authState"] = .string("failed") }
            out["healthStatus"] = .string("failed")
            out["lastCheckedAt"] = .string(NativeTimestampFormat.fractionalUTCOffset(outcome.at))
            return out
        }
        let lastSuccessAt = outcome?.at
        switch verification(lastSuccessAt: lastSuccessAt, now: now, window: window) {
        case .fresh:
            out["authState"] = .string("connected")
            out["healthStatus"] = .string("ok")
            out["lastCheckedAt"] = .string(NativeTimestampFormat.fractionalUTCOffset(lastSuccessAt!))
        case .stale:
            out["healthStatus"] = .string(unverifiedHealth)
            out["lastCheckedAt"] = .string(NativeTimestampFormat.fractionalUTCOffset(lastSuccessAt!))
        case .configured:
            // Without a real check there is no honest lastCheckedAt to retain.
            out["authState"] = .string(configuredAuth)
            out["healthStatus"] = .string(unverifiedHealth)
            out["lastCheckedAt"] = .null
        }
        return out
    }
}
