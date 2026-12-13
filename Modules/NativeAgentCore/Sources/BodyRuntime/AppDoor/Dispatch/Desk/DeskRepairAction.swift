import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `DeskRepairAction.swift` | Desk storage repair receipts, recovery calls and debt settlement |

enum DeskRepairAction {
    static let nextCall = ToolFailureError.call("app", ["action": .string(DeskError.repairAction)])
    static var remedy: JSONValue {
        Repair.remedy(owner: "Desk", nextCall: RepairDebt.readCall(nextCall).value, tap: nil,
                      instruction: DeskError.repairInstruction)
    }

    static func run(dataRoot: URL) async throws -> JSONValue {
        let store = DeskStore(dataRoot: dataRoot)
        let result: DeskStore.JournalRepair
        do { result = try await store.repairJournal() }
        catch let error as DeskError where [.compactionRebuildUnavailable, .compactionBoundaryUnavailable].contains(error) {
            throw ToolFailureError(error.localizedDescription, effects: .none, owner: "Desk",
                tap: "Finder → iCloud Drive → NativeAgent-Backups", personDecides: true, code: "desk_backup_required",
                status: .refused, instruction: DeskError.backupInstruction)
        }
        let changed = !result.preserved.isEmpty || result.finishedCompaction
        var receipt: [String: JSONValue] = [
            "effects": .string(changed ? "occurred" : "none"),
            "detail": .string(changed ? "The Desk has been repaired." : "The Desk's journal and compacted state read cleanly."),
            "lines_kept": .int(Int64(result.linesKept)),
            "lines_set_aside": .array(result.linesSetAside),
            "lines_already_compacted": .array(result.linesAlreadyCompacted.map { .int(Int64($0)) }),
            "items_noted": .array(result.itemsNoted.map(JSONValue.string)),
            "preserved": .array(result.preserved.map { .string($0.path) }),
            "rebuilt_base": .bool(result.rebuiltBase),
            "finished_compaction": .bool(result.finishedCompaction),
        ]
        if let issue = result.compactionIssue {
            receipt["status"] = .string("failed")
            receipt["detail"] = .string("Unreadable Desk records were set aside. Pending compaction still needs repair.")
            receipt["error"] = .string(issue)
            return .object(receipt)
        }
        do {
            try await settle {
                try await settleDebt(in: ExperienceStore.at(dataRoot), desk: store)
            }
            receipt["status"] = .string("ok")
        } catch {
            receipt["status"] = .string("failed")
            receipt["error"] = .string("The Desk reads cleanly. Settlement of the owed repair could not be recorded. \(error.localizedDescription)")
        }
        return .object(receipt)
    }

    private static func settleDebt(in store: isolated ExperienceStore, desk: DeskStore) throws {
        let evidence = Experience.Ref(source: desk.opsPath.path, id: UUID().uuidString.lowercased())
        try RepairOwed.settle(store, operation: DeskError.repairAction, evidence: evidence)
        let oldDoctorOwners = [
            ("doctor.check:status.desk_attention", desk.basePath.path),
            ("doctor.check:status.desk_attention", desk.opsPath.path),
            ("doctor.check:op_log_health", desk.opsPath.path),
            ("doctor.check:op_log_health", "NativeAgent code: op_log_health"),
        ]
        for (operation, owner) in oldDoctorOwners {
            if let debt = try RepairOwed.openDebt(store, operation: operation, owner: owner), debt.outcome?.status == "fail" {
                try store.append([.obligation(key: "repair", phase: .accepted, evidence: evidence)], to: debt.id, durable: true)
            }
        }
    }
}
