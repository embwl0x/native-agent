import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopTickOutcome.swift` | Loop results, pending work and failure receipts |

/// Returning from tick is not success proof; tickOutcome preserves the worker’s real outcome for state and receipts.
public enum LoopTickOutcome: Sendable, Equatable {
    case completed(result: String?)
    /// Health-neutral skips preserve the failure streak, including self-backoff;
    /// ordinary nothing-to-do skips remain health signals.
    case skipped(reason: String, healthNeutral: Bool = false)
    case failed(error: String)

    /// Joining an active tick is health-neutral and preserves the consecutive-failure streak.
    public static let coalescedSkipReason = "coalesced with active tick"
    /// An early OS wake is only a signal; it cannot advance health, counters or the durable cadence.
    public static let notDueSkipReason = "durable cadence not due"

    /// Use health-neutral skips for self-backoff so an operational failure cannot erase its own streak.
    public static func backingOff(reason: String) -> LoopTickOutcome {
        .skipped(reason: reason, healthNeutral: true)
    }

    public static let offPrefix = "off: "
    public static let notNeededPrefix = "not needed: "

    public static func off(_ reason: String) -> LoopTickOutcome {
        .skipped(reason: offPrefix + reason)
    }

    public static func notNeeded(_ reason: String) -> LoopTickOutcome {
        .skipped(reason: notNeededPrefix + reason)
    }

    public static let waitingForSetup = "Waiting for setup to finish"

    /// A shared slot held by other work is busy, not broken; the words name the holder and when to try again.
    public static let busyPrefix = "busy: "

    public static func busy(_ reason: String) -> LoopTickOutcome {
        .skipped(reason: busyPrefix + reason)
    }

    public var isCoalescedSkip: Bool {
        if case .skipped(let reason, _) = self { return reason == Self.coalescedSkipReason }
        return false
    }

    public var isHealthNeutralSkip: Bool {
        if case .skipped(let reason, let healthNeutral) = self {
            return healthNeutral || reason == Self.coalescedSkipReason
        }
        return false
    }
}
