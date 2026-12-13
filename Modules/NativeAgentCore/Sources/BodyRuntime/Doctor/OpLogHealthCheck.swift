import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OpLogHealthCheck.swift` | Check Desk feed readability and compaction |

public struct OpLogHealthCheck: DoctorCheck {
    public let id: String = "op_log_health"
    public let title: String = "Op-Log Health"
    private let root: URL

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        let health: SnapshotTailOpLog.OpLogHealth
        do {
            health = try await DeskStore(dataRoot: root, changeBus: StoreChangeBus()).opLogHealth()
        } catch {
            let file = root.appendingPathComponent("desk/desk_ops.jsonl")
            return CheckResult(source: file.path, nextCall: DeskRepairAction.nextCall,
                id: id, title: title, status: "fail",
                detail: "An op-log feed is unreadable: DeskStore: unreadable — \(error)",
                harm: "Saved work may be unreadable and its history will keep growing.",
                repair: DeskError.repairInstruction)
        }

        switch health.status {
        case .blocked:
            return CheckResult(source: health.path.path, nextCall: DeskRepairAction.nextCall,
                id: id, title: title, status: "fail",
                detail: "Op-log compaction is blocked: \(health.detailLine)",
                harm: "Saved work may be unreadable and its history will keep growing.",
                repair: DeskError.repairInstruction
            )
        case .warn:
            return CheckResult(source: "desk/desk_ops.jsonl",
                id: id, title: title, status: "warn",
                detail: "An op-log feed has grown well past its compaction threshold: \(health.detailLine)",
                owner: .builder
            )
        case .ok:
            return CheckResult(source: "desk/desk_ops.jsonl", id: id, title: title, status: "ok", detail: health.detailLine)
        }
    }
}
