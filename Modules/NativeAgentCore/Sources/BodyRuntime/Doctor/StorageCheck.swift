import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `StorageCheck.swift` | Check required storage scaffold, writability and room left on the disk |

public struct StorageCheck: DoctorCheck {
    public let id: String = "storage"
    public let title: String = "App Storage"
    private let root: URL

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let probe = root.appendingPathComponent(".doctor_probe_\(UUID().uuidString.lowercased())")
            try Data().write(to: probe, options: [.atomic])
            try fm.removeItem(at: probe)
            if let shortage = DiskRoom.shortage(at: root) {
                return CheckResult(source: root.path,
                    id: id,
                    title: title,
                    status: "warn",
                    detail: shortage,
                    harm: "Conversations and memories may not be saved on this Mac.",
                    human_action: "Free space in System Settings → General → Storage.",
                    ask: .permission
                )
            }
            return CheckResult(source: root.path,
                id: id,
                title: title,
                status: "ok",
                detail: "App data is available at \(root.path)",
                repair: nil
            )
        } catch {
            return CheckResult(source: root.path,
                id: id,
                title: title,
                status: "fail",
                detail: "Could not prepare app storage: \(error.localizedDescription)",
                harm: "Conversations and memories cannot be saved on this Mac.",
                human_action: Self.accessStep(root.path),
                ask: .permission
            )
        }
    }

    static func accessStep(_ path: String) -> String {
        """
            Free space in System Settings → General → Storage if the disk is full, or give this user read and write access to \(path) in \
            Finder → Get Info → Sharing & Permissions.
            """
    }
}
