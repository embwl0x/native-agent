import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopTickOutcome.swift` | Loop results, pending work and failure receipts |

public enum LoopTickOutcome: Sendable, Equatable {
    public enum SkipKind: String, Sendable {
        case held, off, busy, unavailable, coalesced, notDue
        case notNeeded = "not needed"

        public func words(_ reason: String) -> String {
            switch self {
            case .off, .busy, .unavailable, .notNeeded: "\(rawValue): \(reason)"
            case .held, .coalesced, .notDue: reason
            }
        }
    }

    case completed(result: String?)
    case skipped(reason: String, healthNeutral: Bool = false, kind: SkipKind = .held)
    case failed(error: String)

    public static let coalescedSkipReason = "coalesced with active tick"
    public static let notDueSkipReason = "durable cadence not due"

    public static func backingOff(reason: String) -> LoopTickOutcome {
        .skipped(reason: reason, healthNeutral: true)
    }

    public static func off(_ reason: String) -> LoopTickOutcome {
        .skipped(reason: reason, kind: .off)
    }

    public static func notNeeded(_ reason: String) -> LoopTickOutcome {
        .skipped(reason: reason, kind: .notNeeded)
    }

    public static let waitingForSetup = "Waiting for setup to finish"

    public static func busy(_ reason: String) -> LoopTickOutcome {
        .skipped(reason: reason, kind: .busy)
    }

    public var isCoalescedSkip: Bool {
        if case .skipped(_, _, .coalesced) = self { return true }
        return false
    }

    public var isHealthNeutralSkip: Bool {
        if case .skipped(_, let healthNeutral, let kind) = self {
            return healthNeutral || kind == .coalesced || kind == .notDue
        }
        return false
    }

    var statusText: String {
        switch self {
        case .completed(let detail): detail ?? "completed"
        case .skipped(let reason, _, let kind): "skipped: " + kind.words(reason)
        case .failed: "failed"
        }
    }
}
