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
            return CheckResult(source: file.path,
                id: id, title: title, status: "fail",
                detail: "An op-log feed is unreadable: DeskStore: unreadable — \(error)",
                harm: "The Desk cannot be opened while its journal cannot be read.")
        }

        switch health.status {
        case .unread:
            return CheckResult(source: health.path.path,
                id: id, title: title, status: "warn",
                detail: health.detailLine,
                harm: "The Desk items those rows belong to may be out of date. Each says so in its notes.",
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
