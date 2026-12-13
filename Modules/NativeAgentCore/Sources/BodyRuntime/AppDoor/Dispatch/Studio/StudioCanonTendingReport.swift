import MindCore
import Foundation
// Blueprint: | `StudioCanonTendingReport.swift` | Studio canon decisions and retained evidence |

public struct StudioCanonTendingReport: Sendable, Equatable {
    public var evaluatedWorks: Int
    public var stagedApprovalIDs: [String]
    public var duplicatesSkipped: Int
    public var nextAt: Date?
    public var audit: StudioRelationAuditReport?
    public var auditReadFailure: String? = nil
    public var auditPersistenceFailure: String? = nil
    public var stagingFailure: String? = nil
    public var proposalFailures: [String] = []
    public var savedCardGaps: [String] = []
    var stagingCancelled = false

    public var failures: [String] {
        [auditReadFailure, auditPersistenceFailure, stagingFailure].compactMap { $0 }
            + proposalFailures + savedCardGaps
    }
}
