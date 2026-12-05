import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `RunLedgerIntegrityCheck.swift` | Check run ledger integrity and retain damage evidence |

private enum DoctorRunLedgerRead {
    static func rowCount(root: URL) throws -> Int? {
        let path = root.appendingPathComponent("runs/runs.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        guard let size = try path.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 12 * 1024 * 1024 else { throw ReadError.oversized }
        let data = try Data(contentsOf: path)
        return try RunLedger.records(from: data).count
    }

    enum ReadError: Error { case oversized }
}

public struct RunLedgerIntegrityCheck: DoctorCheck {
    public let id = "runs.ledger_integrity"
    public let title = "Runs history"
    private let root: URL

    public init(root: URL = defaultDataRoot()) { self.root = root }

    public func run() async -> CheckResult {
        do {
            guard let rowCount = try DoctorRunLedgerRead.rowCount(root: root) else {
                return CheckResult(source: "runs/runs.json", id: id, title: title, status: "ok", detail: "No runs ledger exists yet.")
            }
            return CheckResult(source: "runs/runs.json", id: id, title: title, status: "ok", detail: "Runs ledger readable (\(rowCount) retained rows).")
        } catch DoctorRunLedgerRead.ReadError.oversized {
            return CheckResult(source: "runs/runs.json", id: id, title: title, status: "unmeasured",
                detail: "Runs ledger size is unavailable or exceeds the 12 MiB read budget; its rows were not measured.")
        } catch {
            return CheckResult(source: "runs/runs.json",
                id: id, title: title, status: "warn",
                detail: "The runs ledger (data/runs/runs.json) cannot be read by the Runs page.",
                harm: "Past runs cannot be reviewed in Runs.",
                human_action: ToolFailureError.fileRepairInstruction(root.appendingPathComponent("runs/runs.json"),
                    shape: """
                        This ledger holds RunRecord objects in a JSON array or in an object with a runs array. Preserve every retained run and its \
                        original fields.
                        """))
        }
    }
}
