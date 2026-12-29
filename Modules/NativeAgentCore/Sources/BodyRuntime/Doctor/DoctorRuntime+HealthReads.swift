import Foundation
import NativeAgentCore
import SenseCore
import Synchronization
// Blueprint: | `DoctorRuntime+HealthReads.swift` | Merge live Doctor checks into reports and bound completed-report reuse for support snapshots |

extension DoctorRuntime {
    public static var supportSnapshotDoctorReuseTTL: TimeInterval { 90 }

    public static func mergeReport(_ current: DoctorReport, liveChecks: [CheckResult]) -> DoctorReport {
        var checks = current.checks
        if let aggregate = liveChecks.first(where: { $0.id == DoctorLoopHealth.doctorCheckID }) {
            DoctorLoopRecovery.replace(in: &checks, aggregate: aggregate, details: liveChecks.filter { $0.id.hasPrefix(DoctorLoopRecovery.checkPrefix) })
        }
        for row in liveChecks where !DoctorLoopRecovery.owns(row.id) {
            if let index = checks.firstIndex(where: { $0.id == row.id }) {
                checks[index] = row.carryingReceipt(from: checks[index])
            } else { checks.append(row) }
        }
        let status = current.interrupted == true ? current.status : DoctorReadout.doctorRollup(checks.map(\.status))
        return DoctorReport(status: status, repaired: current.repaired, checks: checks, interrupted: current.interrupted)
    }

    public static func reusableSupportReport(
        report: DoctorReport?, completedAt: Date?, now: Date = Date()
    ) -> DoctorReport? {
        guard let report, let completedAt else { return nil }
        let age = now.timeIntervalSince(completedAt)
        return age >= 0 && age < supportSnapshotDoctorReuseTTL ? report : nil
    }
}
