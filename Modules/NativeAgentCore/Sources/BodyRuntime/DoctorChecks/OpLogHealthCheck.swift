import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OpLogHealthCheck.swift` | Check Desk feed readability and compaction |

/// Preserve undecodable/newer feed rows during compaction; missing feeds can bootstrap, unreadable feeds cannot.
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
            health = try await SwiftNativeDeskStore(dataRoot: root, changeBus: StoreChangeBus()).opLogHealth()
        } catch {
            let file = root.appendingPathComponent("desk/desk_ops.jsonl")
            return CheckResult(source: file.path,
                id: id, title: title, status: "fail",
                detail: "An op-log feed is unreadable: DeskStore: unreadable — \(error)",
                harm: "Saved work may be unreadable and its history will keep growing.",
                human_action: ToolFailureError.fileRepairInstruction(file,
                    shape: """
                        This is an append-only JSONL operation feed for its saved work store. Preserve the original operation identities, ordering \
                        and payloads, including rows from newer versions.
                        """))
        }

        switch health.status {
        case .blocked:
            // Rows a newer build wrote are valid; only a build that reads them can compact them.
            return CheckResult(source: health.path.path,
                id: id, title: title, status: "fail",
                detail: "Op-log compaction is blocked: \(health.detailLine)",
                harm: "Saved work may be unreadable and its history will keep growing.",
                owner: .builder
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
