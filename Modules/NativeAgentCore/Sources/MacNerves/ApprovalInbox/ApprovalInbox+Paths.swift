import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ApprovalInbox+Paths.swift` | Where approvals and their spends are kept |

extension ApprovalInbox {
    public nonisolated static let folderName = "workflows"

    nonisolated static func effectSpendPath(root: URL) -> URL {
        approvalsDirectory(root: root).appendingPathComponent("effect_spends.json")
    }

    nonisolated static func injectionSpendPath(root: URL) -> URL {
        approvalsDirectory(root: root).appendingPathComponent("injection_spends.json")
    }

    nonisolated static func approvalsPath(root: URL) -> URL {
        approvalsDirectory(root: root).appendingPathComponent("requests.json")
    }

    private nonisolated static func approvalsDirectory(root: URL) -> URL {
        root.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent("approvals", isDirectory: true)
    }
}
