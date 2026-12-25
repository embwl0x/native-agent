import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ConnectorHealthDecay.swift` | Connector proof freshness and receipt-backed health decay. |

public enum ConnectorHealthDecay {
    public static let provenWindow: TimeInterval = 7 * 24 * 60 * 60

    public static let unverifiedHealth = "unverified"

    static func apply(to row: inout [String: JSONValue], outcome: ConnectorProofLedger.Outcome?, now: Date) {
        row["authState"] = .string("configured")
        row["healthStatus"] = .string(unverifiedHealth)
        row["lastCheckedAt"] = .null
        guard let outcome else { return }
        row["lastCheckedAt"] = .string(NativeTimestampFormat.fractionalUTCOffset(outcome.at))
        if !outcome.succeeded {
            if outcome.authorizationFailed { row["authState"] = .string("failed") }
            row["healthStatus"] = .string("failed")
        } else if now.timeIntervalSince(outcome.at) <= provenWindow {
            row["authState"] = .string("connected")
            row["healthStatus"] = .string("ok")
        }
    }
}
