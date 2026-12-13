import SenseCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoctorLoopRecovery.swift` | `DoctorLoopRecovery` enum; `checks`, `repair` over core loop-manager state |

public enum DoctorLoopRecovery {
    public static let checkPrefix = "live.background_loop."

    struct RegistrationReading: Sendable {
        let statuses: [LoopStatus]
        let managerRunning: Bool
        let configured: [String: LoopRegistration]
        let checkedAt: Date
    }

    static func readRegistrations(manager: SenseCore.BackgroundLoopLifetimes) async -> RegistrationReading {
        let statuses = await manager.status()
        let managerRunning = await manager.isRunning()
        let configured = await manager.configuredLoops()
        return RegistrationReading(statuses: statuses, managerRunning: managerRunning, configured: configured, checkedAt: Date())
    }

    static func failureHistoryUnavailable(_ error: any Error) -> CheckResult {
        CheckResult(source: "Loop failure details", id: DoctorLoopHealth.doctorCheckID,
            title: "Background Loops", status: "unmeasured",
            detail: "Loop failure history is unavailable: \(error.localizedDescription)",
            human_action: "Preserve and repair the background loop failure ledger, then run Doctor again.")
    }

    static func checks(
        reading: RegistrationReading,
        receipts: [String: [DoctorLoopHealth.FailureIncident]],
        dataRoot: URL,
        friendlyLoopName: (String) -> String
    ) async -> [CheckResult] {
        let configured = reading.configured
        let byID = Dictionary(uniqueKeysWithValues: reading.statuses.map { ($0.name, $0) })
        let verdicts = DoctorLoopHealth.evaluate(observations: reading.statuses, recentFailureDates: receipts, now: reading.checkedAt)
        let verdictByID = Dictionary(uniqueKeysWithValues: verdicts.map { ($0.loopId, $0) })
        let loopIDs = Set(configured.keys).union(byID.keys)
        var pending: Set<String> = []
        do {
            let open = try await ExperienceStore.at(dataRoot).projection()
            for id in loopIDs {
                let owed = open.filter { $0.owes["repair"]?.phase.isSettled == false
                    && RepairDebt($0).operation == "doctor.check:" + checkPrefix + id }
                if owed.contains(where: { experience in
                    guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(experience.at),
                          let status = byID[id],
                          let clean = status.lastError == nil ? status.lastRun : status.lastSuccessfulWorkAt else { return true }
                    return clean <= at
                }) { pending.insert(id) }
            }
        } catch {
            if error is CancellationError { return [] }
            return [CheckResult(source: "experiences/experiences.sqlite",
                id: "doctor.repair_store", title: "Repairs owed", status: "fail",
                detail: "Background work repair obligations could not be read: \(error.localizedDescription)",
                human_action: ToolFailureError.fileRepairInstruction(dataRoot.appendingPathComponent("experiences/experiences.sqlite"),
                    shape: """
                        This SQLite experience store retains original experiences, claims, evidence and obligation phases. Preserve their identities and \
                        settlement history.
                        """))]
        }
        var evidence: [String: String] = [:]
        for id in loopIDs {
            if let backup = configured[id]?.runner as? OffDiskBackupRunner { evidence[id] = await backup.doctorEvidence() }
        }
        return loopIDs.sorted().map { id in
            let status = byID[id]
            let verdict = verdictByID[id]
            let level = verdict?.level ?? .fail
            let off = level == .off || level == .notNeeded
            let waiting = pending.contains(id) && !off
            let state = (verdict?.detail ?? "The app-owned loop is absent from the live manager.")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
                + (waiting ? "; repair remains owed until this loop completes a clean tick" : "")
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
            let detail = timing + "; "
                + NativeAppSecretRedactor.redactText(String(state.prefix(700))) + lastFailure + ownerEvidence + "."
            let failure = [status?.lastError, status?.lastResult].compactMap { $0 }.joined(separator: " ")
            let action = MaintenanceBackgroundWork.loopSettingFix(loopId: id, error: failure)
            let missingRegistration = !off && reading.managerRunning && configured[id] != nil && status?.running != true
            let offline = ["network", "offline", "timed out", "not connected to the internet"].contains { failure.lowercased().contains($0) }
            let durable = missingRegistration || (level.isFault && action?.ask != nil) || (level == .fail && !offline)
            return CheckResult(source: action?.step ?? "Background loop registration: " + id,
                id: checkPrefix + id,
                title: "Background loop: \(friendlyLoopName(id))",
                status: missingRegistration || level == .fail ? "fail" : level == .warn || waiting ? "warn" : level.statusText,
                detail: detail,
                harm: missingRegistration ? "\(friendlyLoopName(id)) has no running registration."
                    : durable ? "\(friendlyLoopName(id)) is failing or is not being done on schedule." : nil,
                human_action: !level.isFault ? nil : action?.step,
                ask: !level.isFault ? nil : action?.ask,
                owner: durable && action == nil ? .builder : nil
            )
        }
    }

    public static func repair(
        checkID: String,
        manager: SenseCore.BackgroundLoopLifetimes,
        restart: @escaping @Sendable (String) async -> LoopRestartOutcome
    ) async -> DoctorExecutableRepair? {
        guard checkID.hasPrefix(checkPrefix) else { return nil }
        let id = String(checkID.dropFirst(checkPrefix.count))
        guard MaintenanceBackgroundWork.hotReloadableLoopIDs.contains(id),
              await manager.isRunning() else { return nil }
        let configured = await manager.configuredLoops()
        guard configured[id] != nil else { return nil }
        let statuses = await manager.status()
        let status = statuses.first(where: { $0.name == id })
        guard status?.executing != true else { return nil }
        guard status?.running != true else { return nil }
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
            guard let after = await manager.status().first(where: { $0.name == id }),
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
