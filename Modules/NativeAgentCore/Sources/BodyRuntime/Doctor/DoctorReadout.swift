import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
import DeskCore
// Blueprint: | `DoctorReadout.swift` | Persist Doctor snapshots and project readings and repairs |

public enum DoctorReadout {
    private static let launchID = UUID().uuidString

    public static func repairProjection(_ rows: [CheckResult], dataRoot: URL) async -> [CheckResult] {
        let measuredIDs = Set(rows.filter { $0.repairExperience == nil }.map(\.id))
        let rows = rows.compactMap { row -> CheckResult? in
            guard row.repairExperience != nil else { return row }
            guard !measuredIDs.contains(row.checkID),
                  row.repairExperience?.outcome?.domain.hasPrefix("doctor.check:") == true else { return nil }
            var reading = row
            reading.id = row.checkID
            reading.repairExperience = nil
            return reading
        }
        do {
            let open = try await ExperienceStore.at(dataRoot).projection()
            let repairs = open.filter { RepairOwed.isOwed($0) }
            let owed = repairs.map { experience -> CheckResult in
                let reading = rows.first { experience.outcome?.domain == "doctor.check:" + $0.id }
                let face = RepairDebt(experience).readout(experience)
                let deskCall = reading?.nextCall == DeskRepairAction.nextCall ? reading?.nextCall : nil
                return CheckResult(source: reading?.source ?? face.owner,
                    nextCall: deskCall,
                    id: experience.id, title: face.title, status: reading?.status ?? face.state ?? "unmeasured", detail: face.words,
                    harm: reading?.harm, repair: reading?.repair, receipt: reading?.receipt, repairApplied: reading?.repairApplied,
                    human_action: deskCall == nil ? face.tap : nil,
                    repair_available: reading?.repair_available, automaticRepairEligible: reading?.automaticRepairEligible,
                    ask: reading?.ask, owner: reading?.owner, repairExperience: experience)
            }
            let owedIDs = Set(owed.map { $0.checkID })
            return rows.filter { !owedIDs.contains($0.id) || $0.ask != nil } + owed
        } catch {
            if error is CancellationError { return rows }
            return rows + [CheckResult(source: "experiences/experiences.sqlite",
                id: "doctor.repair_store", title: "Repairs owed", status: "fail",
                detail: "Repair obligations could not be read: \(error.localizedDescription)",
                human_action: ToolFailureError.fileRepairInstruction(dataRoot.appendingPathComponent("experiences/experiences.sqlite"),
                    shape: """
                        This SQLite experience store retains original experiences, claims, evidence and obligation phases. Preserve their identities \
                        and settlement history.
                        """))]
        }
    }

    public static func recordReadings(_ rows: [CheckResult], dataRoot: URL, settledWarning: String? = nil) async {
        let measurement = UUID().uuidString
        for row in rows where row.repairExperience == nil {
            let operation = "doctor.check:" + row.id
            let evidence = Experience.Ref(source: "doctor", id: measurement + ":" + row.id)
            if DoctorSafeRepairPolicy.isAdverse(row.status), row.ask == nil,
               let owner = row.repairOwner, row.repairCall != nil || row.repairTap != nil {
                var owing = RepairOwed.owing(id: evidence.id, kind: .act, evidence: [evidence],
                    operation: operation, owner: owner, words: row.repairFace,
                    lever: row.repairCall == DeskRepairAction.nextCall ? DeskError.repairAction : nil,
                    nextCall: row.repairCall, tap: row.repairTap, status: row.status)
                owing.met = evidence
                await ExperienceStore.record(dataRoot, "repair:" + operation, [.repair(.owe(owing))]).value
            } else if ["ok", "off", "not needed"].contains(row.status) || (row.status == "warn" && row.id == settledWarning) {
                await RepairOwed.settle(dataRoot, operation: operation, evidence: evidence).value
            }
        }
    }

    public static func persistDoctorSnapshot(
        _ results: [CheckResult], to path: URL, runAt: String, measuredAt: String
    ) async throws {
        try await DurableFiles.withFileLock(path) {
            let rows = await repairProjection(results, dataRoot: path.deletingLastPathComponent().deletingLastPathComponent())
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try await DurableFiles.writeJSON(.object([
                "checks": try JSONValue.parse(try enc.encode(rows)), "runAt": .string(runAt), "measuredAt": .string(measuredAt),
                "launchID": .string(launchID),
            ]), to: path)
        }
    }

    public static func supportSnapshotOfflineRollup(_ checks: [CheckResult]) -> String {
        doctorRollup(
            checks
                .filter { !$0.checkID.hasPrefix("live.") }
                .map(\.status)
        )
    }

    public static func doctorRollup(_ statuses: [String]) -> String {
        let buckets = statuses.map(DoctorPlainCopy.bucket)
        if buckets.contains("failing") { return "fail" }
        if buckets.contains("warning") { return "warn" }
        if buckets.isEmpty || buckets.contains("unclear") { return "unknown" }
        if buckets.contains("reading") { return "unmeasured" }
        return "ok"
    }
}
