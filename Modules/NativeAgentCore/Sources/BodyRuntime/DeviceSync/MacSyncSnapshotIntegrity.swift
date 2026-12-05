import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacSyncSnapshotIntegrity.swift` | Checked integrity reconciliation of files in the phone snapshot manifest. |

enum MacSyncSnapshotIntegrity {
    static let maximumSnapshotBytes = 8 * 1024 * 1024

    struct Report: Equatable {
        let retainedDigests: [String: SnapshotFileDigest]
        let missingManagedFiles: [String]
        let mismatchedManagedFiles: [String]
        let unreadableManagedFiles: [String]

        var requiresRepair: Bool {
            !missingManagedFiles.isEmpty
                || !mismatchedManagedFiles.isEmpty
                || !unreadableManagedFiles.isEmpty
        }

        var integrityFailures: [String] {
            (missingManagedFiles.map { "\($0) is missing" }
                + mismatchedManagedFiles.map { "\($0) digest mismatch" }
                + unreadableManagedFiles.map { "\($0) unreadable" })
                .sorted()
        }
    }

    /// Repair only current manifest files; stale digest keys cannot justify rebuilding files outside the phone contract.
    static func reconcile(
        digests: [String: SnapshotFileDigest],
        in directory: URL
    ) -> Report {
        let managedFilenames = Set(NAMobileSnapshotGroup.allCases.flatMap(\.filenames))
        let fileManager = FileManager.default
        var retained: [String: SnapshotFileDigest] = [:]
        var missing: [String] = []
        var mismatched: [String] = []
        var unreadable: [String] = []

        for (filename, expectedDigest) in digests {
            let isManaged = managedFilenames.contains(filename)
            let url = directory.appendingPathComponent(filename)
            guard fileManager.fileExists(atPath: url.path) else {
                if isManaged { missing.append(filename) }
                continue
            }
            guard isManaged else {
                continue
            }
            do {
                let attributes = try fileManager.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      let byteCount = attributes[.size] as? NSNumber,
                      byteCount.intValue >= 0,
                      byteCount.intValue <= maximumSnapshotBytes else {
                    unreadable.append(filename)
                    continue
                }
                let actualDigest = digest(try VolumeIO.contents(of: url))
                guard actualDigest == expectedDigest.wire else {
                    mismatched.append(filename)
                    continue
                }
                retained[filename] = expectedDigest
            } catch {
                unreadable.append(filename)
            }
        }
        return Report(
            retainedDigests: retained,
            missingManagedFiles: missing.sorted(),
            mismatchedManagedFiles: mismatched.sorted(),
            unreadableManagedFiles: unreadable.sorted()
        )
    }

    static func digest(_ data: Data) -> String {
        SHA256Hex.of(data)
    }
}
