import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `RunLedgerIntegrityCheck.swift` | Check run ledger integrity and retain damage evidence |

public struct RunLedgerIntegrityCheck: DoctorCheck {
    public let id = "runs.ledger_integrity"
    public let title = "Runs history"
    private let root: URL

    public init(root: URL = defaultDataRoot()) { self.root = root }

    public func run() async -> CheckResult {
        let source = RunLedger.relativePath
        do {
            guard let records = try RunLedger.read(dataRoot: root, forInspection: true) else {
                return CheckResult(source: source, id: id, title: title, status: "ok", detail: "No runs ledger exists yet.")
            }
            return CheckResult(source: source, id: id, title: title, status: "ok", detail: "Runs ledger readable (\(records.count) retained rows).")
        } catch RunLedger.ReadError.oversized {
            let limitMiB = RunLedger.inspectionByteLimit / (1024 * 1024)
            return .unread(source: source, id: id, title: title,
                detail: "The runs ledger exceeds the \(limitMiB) MiB read budget.",
                recovery: ToolFailureError.fileRepairInstruction(RunLedger.filePath(in: root), shape: RunLedger.repairShape))
        } catch {
            return CheckResult(source: source,
                id: id, title: title, status: "warn",
                detail: "The runs ledger (data/\(source)) cannot be read by the Runs page.",
                harm: "Past runs cannot be reviewed in Runs.",
                human_action: ToolFailureError.fileRepairInstruction(RunLedger.filePath(in: root), shape: RunLedger.repairShape))
        }
    }
}
