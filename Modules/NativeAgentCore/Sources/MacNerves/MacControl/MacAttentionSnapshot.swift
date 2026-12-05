import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacAttentionSnapshot.swift` | Bounded Mac attention session readout |

public struct MacAttentionSnapshot: Sendable, Equatable {
    public let sessionId: String
    public let startedAt: Date
    public let expiresAt: Date
    public let sequence: Int64
    public let observedSequence: Int64
    public let userSequence: Int64
    public let observedUserSequence: Int64
    public let counts: [MacAttentionActivityKind: Int]
    public let lastActivity: MacAttentionActivity?
    public let latestViewId: String?
    public let driverAllowed: Bool
    public let driverGeneration: UInt64

    public var yieldRequired: Bool { !driverAllowed || userSequence > observedUserSequence }
    public var refreshRequired: Bool { sequence > observedSequence }

    public func toJSON() -> JSONValue {
        var countObject: [String: JSONValue] = [:]
        for kind in MacAttentionActivityKind.allCases {
            countObject[kind.rawValue] = .int(Int64(counts[kind, default: 0]))
        }
        var object: [String: JSONValue] = [
            "active": .bool(true),
            "session": .string(sessionId),
            "started_at": .string(NativeTimestampFormat.plainZulu(startedAt)),
            "expires_at": .string(NativeTimestampFormat.plainZulu(expiresAt)),
            "sequence": .int(sequence),
            "observed_sequence": .int(observedSequence),
            "user_sequence": .int(userSequence),
            "observed_user_sequence": .int(observedUserSequence),
            "yield_required": .bool(yieldRequired),
            "refresh_required": .bool(refreshRequired),
            "counts": .object(countObject),
            "view": latestViewId.map { .string($0) } ?? .null,
            "wait_timed_out": .bool(false),
            "driver": .string(driverAllowed ? "agent" : "user"),
            "driver_generation": .int(Int64(clamping: driverGeneration)),
        ]
        if let lastActivity {
            var activity: [String: JSONValue] = [
                "kind": .string(lastActivity.kind.rawValue),
                "at": .string(NativeTimestampFormat.plainZulu(lastActivity.occurredAt)),
            ]
            if let x = lastActivity.pointerX, let y = lastActivity.pointerY {
                activity["pointer"] = .object(["x": .double(x), "y": .double(y)])
            }
            object["last_activity"] = .object(activity)
        } else {
            object["last_activity"] = .null
        }
        return .object(object)
    }
}
