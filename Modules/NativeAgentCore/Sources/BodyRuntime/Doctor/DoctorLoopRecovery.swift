import SenseCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoctorLoopRecovery.swift` | `DoctorLoopRecovery` enum; `checks`, `repair` over core loop-manager state |

public enum DoctorLoopRecovery {
    public static let checkPrefix = "live.background_loop."

    static func owns(_ id: String) -> Bool { id == DoctorLoopHealth.doctorCheckID || id.hasPrefix(checkPrefix) }

    static func replace(in checks: inout [CheckResult], aggregate: CheckResult, details: [CheckResult]) {
        let old = checks.filter { owns($0.id) }
        var fresh = details.map { row in row.carryingReceipt(from: old.first { $0.id == row.id }) }
        for row in old where row.id.hasPrefix(checkPrefix) && row.repairApplied != nil && !details.contains(where: { $0.id == row.id }) {
            fresh.append(CheckResult.unread(source: "Background loops", id: row.id, title: row.title,
                detail: "I couldn't verify this loop after repair. " + aggregate.detail).carryingReceipt(from: row))
        }
        let summary = aggregate.carryingReceipt(from: old.first { $0.id == aggregate.id })
        if let index = checks.firstIndex(where: { $0.id == summary.id }) { checks[index] = summary }
        else { checks.append(summary) }
        let first = checks.firstIndex { $0.id.hasPrefix(checkPrefix) } ?? checks.endIndex
        checks.removeAll { $0.id.hasPrefix(checkPrefix) }
        checks.insert(contentsOf: fresh, at: first)
    }

    private struct RegistrationReading: Sendable {
        let statuses: [LoopStatus]
        let managerRunning: Bool
        let configured: [String: LoopRegistration]
    }

    private static func readRegistrations(manager: SenseCore.BackgroundLoopLifetimes, only id: String? = nil) async -> RegistrationReading {
        let statuses = await manager.status(only: id)
        let managerRunning = await manager.isRunning()
        let configured = await manager.configuredLoops()
        return RegistrationReading(statuses: statuses, managerRunning: managerRunning, configured: configured)
    }

    static func failureHistoryUnavailable(_ error: any Error) -> CheckResult {
        CheckResult(source: "Loop failure details", id: DoctorLoopHealth.doctorCheckID,
            title: "Background Loops", status: "fail",
            detail: "Loop failure history is unavailable: \(error.localizedDescription)",
            human_action: "Preserve and repair the background loop failure ledger, then run Doctor again.")
    }

    static func measure(manager: SenseCore.BackgroundLoopLifetimes, dataRoot: URL) async
        -> (aggregate: CheckResult, details: [CheckResult], verdicts: [LoopHealthVerdict]) {
        let reading = await readRegistrations(manager: manager)
        let receipts: [String: [DoctorLoopHealth.FailureIncident]]
        do { receipts = try await DoctorLoopHealth.recentFailureDates(dataRoot: dataRoot) }
        catch { return (failureHistoryUnavailable(error), [], []) }
        let now = Date()
        let verdicts = DoctorLoopHealth.evaluate(observations: reading.statuses, recentFailureDates: receipts, now: now)
        let aggregate = DoctorLoopHealth.doctorCheck(observations: reading.statuses, verdicts: verdicts, now: now)
        return (aggregate, await checks(reading: reading, verdicts: verdicts), verdicts)
    }

    private static func checks(reading: RegistrationReading, verdicts: [LoopHealthVerdict]) async -> [CheckResult] {
        let configured = reading.configured
        let byID = Dictionary(uniqueKeysWithValues: reading.statuses.map { ($0.name, $0) })
        let verdictByID = Dictionary(uniqueKeysWithValues: verdicts.map { ($0.loopId, $0) })
        let loopIDs = Set(configured.keys).union(byID.keys)
        var evidence: [String: String] = [:]
        for id in loopIDs {
            if let backup = configured[id]?.runner as? OffDiskBackupRunner { evidence[id] = await backup.doctorEvidence() }
        }
        return loopIDs.sorted().map { id in
            let name = DoctorPlainCopy.friendlyLoopName(id)
            let status = byID[id]
            let verdict = verdictByID[id]
            let level = verdict?.level ?? .fail
            let off = level == .off || level == .notNeeded
            let state = (verdict?.detail ?? "The app-owned loop is absent from the live manager.")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
            let lastFailure = status?.lastError.map {
                """
        ; last failure: \
        \(NativeAppSecretRedactor.redactText(String($0.prefix(500))).trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines)))
        """
            } ?? ""
            let ownerEvidence = evidence[id].map { "; " + $0 } ?? ""
            let timing: String
            if let wake = configured[id]?.runner?.wake {
                if let period = wake.period {
                    let seconds = Int(period)
                    let (count, unit) = seconds >= 3_600 && seconds % 3_600 == 0 ? (seconds / 3_600, "hour")
                        : seconds >= 60 && seconds % 60 == 0 ? (seconds / 60, "minute") : (seconds, "second")
                    timing = count == 1 ? "Every \(unit)" : "Every \(count) \(unit)s"
                }
                else { timing = "Runs on change; never periodically overdue" }
            } else { timing = "Configured wake unavailable" }
            let elapsed = status?.lastDuration.map {
                "Last run took " + $0.formatted(.units(allowed: [.hours, .minutes, .seconds, .milliseconds], width: .wide, maximumUnitCount: 2)) + ". "
            } ?? ""
            let detail = elapsed + timing + "; "
                + NativeAppSecretRedactor.redactText(String(state.prefix(700))) + lastFailure + ownerEvidence + "."
            let failure = [status?.lastError, status?.lastResult].compactMap { $0 }.joined(separator: " ")
            let action = MaintenanceBackgroundWork.loopSettingFix(loopId: id, error: failure)
            let missingRegistration = !off && reading.managerRunning && configured[id] != nil && status?.running != true
            let lower = failure.lowercased()
            let offline = ["network", "offline", "timed out", "not connected to the internet"].contains { lower.contains($0) }
            let durable = missingRegistration || (level.isFault && action?.ask != nil) || (level == .fail && !offline)
            let shown = missingRegistration || level == .fail ? "fail" : level == .warn ? "warn" : level.statusText
            let ask = level.isFault ? action?.ask : nil
            return CheckResult(source: action?.step ?? "Background loop registration: " + id,
                id: checkPrefix + id,
                title: "Background loop: \(name)",
                status: shown,
                detail: detail,
                harm: missingRegistration ? "\(name) has no running registration."
                    : durable ? "\(name) is failing or is not being done on schedule." : nil,
                human_action: !level.isFault ? nil : action?.step,
                repair_available: ask == nil && DoctorSafeRepairPolicy.isAdverse(shown) && restartable(id, in: reading),
                ask: ask,
                owner: durable && action == nil ? .builder : nil
            )
        }
    }

    private static func restartable(_ id: String, in reading: RegistrationReading) -> Bool {
        let status = reading.statuses.first { $0.name == id }
        return MaintenanceBackgroundWork.hotReloadableLoopIDs.contains(id) && reading.managerRunning && reading.configured[id] != nil
            && status?.executing != true && status?.running != true
    }

    public static func repair(
        checkID: String,
        manager: SenseCore.BackgroundLoopLifetimes,
        restart: @escaping @Sendable (String) async -> LoopRestartOutcome
    ) async -> DoctorExecutableRepair? {
        guard checkID.hasPrefix(checkPrefix) else { return nil }
        let id = String(checkID.dropFirst(checkPrefix.count))
        guard restartable(id, in: await readRegistrations(manager: manager, only: id)) else { return nil }
        return DoctorExecutableRepair(checkID: checkID) {
            guard await manager.isRunning(),
                  await manager.configuredLoops()[id] != nil else {
                return .unverified("Repair skipped: \(id) is no longer in the running app's loop configuration.")
            }
            let outcome = await restart(id)
            if let message = outcome.surfaceMessage {
                return .unverified("Repair attempted: \(message)")
            }
            let restartedAt = Date()
            guard let after = await manager.status(only: id).first,
                  after.running else {
                return .unverified("Repair attempted: \(id) is still missing or stopped.")
            }
            if let successfulAt = after.lastSuccessfulWorkAt, successfulAt > restartedAt {
                return .completed("Completed: restarted \(id)'s app-owned registration and confirmed its next successful run.")
            }
            return .unverified("Restarted \(id)'s app-owned registration; recovery unverified until its next successful run.")
        }
    }

}
