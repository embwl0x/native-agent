import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `MacSyncEngine+SnapshotFaces.swift` | Face change capture and reuse inside the owning snapshot pass. |

extension MacSyncEngine {
    nonisolated static let facesSnapshotFilename = "faces.json"
    static var lastFaceBuild: (directory: URL, generation: UInt64, inputs: [String: PartFaceSnapshot], digest: SnapshotFileDigest)?

    func noteSnapshotFacesChanged() {
        guard isActive else { return }
        if snapshotWriteInFlight {
            snapshotFacesDirty = true
        } else {
            requestWorkActivityPublication()
        }
    }

    private nonisolated static func sameFaceRevisions(
        _ lhs: [String: PartFaceSnapshot], _ rhs: [String: PartFaceSnapshot]
    ) -> Bool? {
        guard lhs.count == rhs.count else { return false }
        for (id, left) in lhs {
            guard let right = rhs[id] else { return false }
            guard let leftRev = left.pageRevision, let rightRev = right.pageRevision else { return nil }
            if leftRev != rightRev { return false }
        }
        return true
    }

    func writeFaceSnapshots(
        in snapshotDir: URL, lifecycleGeneration: UInt64, readRevision: Double,
        changed: inout [String: SnapshotCommit], skipped: inout [String: String], attempted: inout Set<String>
    ) async -> [String: PartFaceSnapshot]? {
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return nil }
        snapshotFacesDirty = false
        do {
            let snapshots = try await sync.owner.pageFaces()
            let facesUnchanged: Bool
            if let built = Self.lastFaceBuild, built.directory == snapshotDir, built.generation == lifecycleGeneration,
               snapshotFileDigests[Self.facesSnapshotFilename] == built.digest, sync.bridge.lastPublishedMobileSnapshotStatus[.faces] != nil {
                if let fast = Self.sameFaceRevisions(snapshots, built.inputs) {
                    facesUnchanged = fast
                } else {
                    facesUnchanged = await MobileSnapshotBuilder.shared.build { snapshots == built.inputs }
                }
            } else {
                facesUnchanged = false
            }
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return nil }
            if facesUnchanged {
                attempted.insert("faces")
                return nil
            }
            Self.lastFaceBuild = nil
            let (data, tableOmission) = try await MobileSnapshotBuilder.shared.faces(snapshots, studio: MakeStudio(dataRoot: sync.dataRoot))
            await writeSnapshot(.built(data), to: Self.facesSnapshotFilename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                changed: &changed, skipped: &skipped, attempted: &attempted, alreadyWireBytes: true)
            if let tableOmission {
                if skipped["faces"] == nil { skipped["_message.faces"] = "The Table drawing is unavailable." }
                skipped["faces"] = skipped["faces"].map { $0 + ". " + tableOmission } ?? tableOmission
            }
            return snapshots
        } catch {
            await writeSnapshot(.skipped("face encoding failed: \(error.localizedDescription)"), to: Self.facesSnapshotFilename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                changed: &changed, skipped: &skipped, attempted: &attempted)
            return nil
        }
    }
}
