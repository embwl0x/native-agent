import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
import DeskCore
// Blueprint: | `DoctorReadout.swift` | Persist Doctor snapshots and roll up their checks |

public enum DoctorReadout {
    private static let launchID = UUID().uuidString

    public static func persistDoctorSnapshot(
        _ rows: [CheckResult], to path: URL, runAt: String, measuredAt: String, interrupted: Bool = false
    ) async throws {
        try await DurableFiles.withFileLock(path) {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try await DurableFiles.writeJSON(.object([
                "checks": try JSONValue.parse(try enc.encode(rows)), "runAt": .string(runAt), "measuredAt": .string(measuredAt),
                "launchID": .string(launchID), "interrupted": .bool(interrupted),
            ]), to: path)
        }
    }

    public static func supportSnapshotOfflineRollup(_ checks: [CheckResult]) -> String {
        doctorRollup(
            checks
                .filter { !$0.id.hasPrefix("live.") }
                .map(\.status)
        )
    }

    public static func doctorRollup(_ statuses: [String]) -> String {
        let buckets = statuses.map(DoctorPlainCopy.bucket)
        if buckets.contains("failing") { return "fail" }
        if buckets.contains("warning") { return "warn" }
        if buckets.contains("unread") { return "unread" }
        if buckets.isEmpty || buckets.contains("unclear") { return "unknown" }
        if buckets.allSatisfy({ $0 == "reading" }) { return "unmeasured" }
        return "ok"
    }
}
