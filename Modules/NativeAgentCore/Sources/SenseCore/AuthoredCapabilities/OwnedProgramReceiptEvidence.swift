import Foundation
import PersistenceCore
// Blueprint: | `OwnedProgramReceiptEvidence.swift` | Evidence returned by authored program tool calls |

public struct OwnedProgramReceiptEvidence: Sendable {
    public enum Verdict: Sendable { case succeeded, failed, unspecified, unconfirmed }

    public let successful: Bool
    public let waiting: Bool
    public let verdict: Verdict
    public let pending: Bool
    public let effectUnconfirmed: Bool
    public init(successful: Bool, waiting: Bool, verdict: Verdict, pending: Bool, effectUnconfirmed: Bool) {
        self.successful = successful; self.waiting = waiting; self.verdict = verdict
        self.pending = pending; self.effectUnconfirmed = effectUnconfirmed
    }
}
