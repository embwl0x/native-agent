import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import SenseCore
// Blueprint: | `MacSyncEngine+SnapshotFiles.swift` | Revisioned wire bytes, checked file commits, publication and staleness accounting. |

extension MacSyncEngine {
    typealias SnapshotCommit = (bytes: Data, digest: SnapshotFileDigest)

    func writeSnapshot<T: Encodable & Sendable>(
        _ value: T, to filename: String, in snapshotDir: URL,
        lifecycleGeneration: UInt64, readRevision: Double,
        changed: inout [String: SnapshotCommit], skipped: inout [String: String], attempted: inout Set<String>,
        rebuilding: Bool = false
    ) async {
        let build: SnapshotGroupBuild
        do { build = .built(try await encodeSnapshot(value)) }
        catch { build = .skipped("encoding failed: \(error.localizedDescription)") }
        await writeSnapshot(build, to: filename, in: snapshotDir,
            lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
            changed: &changed, skipped: &skipped, attempted: &attempted, rebuilding: rebuilding)
    }

    func writeSnapshot(
        _ build: SnapshotGroupBuild, to filename: String, in snapshotDir: URL,
        lifecycleGeneration: UInt64, readRevision: Double,
        changed: inout [String: SnapshotCommit], skipped: inout [String: String], attempted: inout Set<String>,
        alreadyWireBytes: Bool = false, rebuilding: Bool = false
    ) async {
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        let group = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        attempted.insert(group)
        switch build {
        case .skipped(let reason): skipped[group] = reason
        case .built(let data):
            switch await writeSnapshotData(data, to: filename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                alreadyWireBytes: alreadyWireBytes, rebuilding: rebuilding) {
            case .changed(let bytes, let digest): changed[filename] = (bytes, digest)
            case .failed(let reason): skipped[group] = "write failed: \(reason)"
            case .unchanged: break
            }
        }
    }

    func commitSnapshots(
        _ changed: [String: SnapshotCommit], skipped: [String: String], attempted: Set<String>, in snapshotDir: URL,
        lifecycleGeneration: UInt64, readRevision: Double, republish: Bool = false
    ) async {
        var committedSnapshots = changed
        var skippedSnapshotGroups = skipped
        var attemptedSnapshotGroups = attempted
        let faceInputs = await writeFaceSnapshots(in: snapshotDir, lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
            changed: &committedSnapshots, skipped: &skippedSnapshotGroups, attempted: &attemptedSnapshotGroups)
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        let digests = snapshotFileDigests
        let prunedDigests = await MobileSnapshotBuilder.shared.build { Self.digestsPrunedToExistingFiles(digests, in: snapshotDir) }
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        if prunedDigests.count != snapshotFileDigests.count {
            snapshotFileDigests = prunedDigests
            await saveSnapshotDigests()
        }
        let publication: [NAMobileSnapshotGroup: DeviceSyncError]?
        if republish || !committedSnapshots.isEmpty {
            publication = await publishChangedSnapshots(
                committedSnapshots,
                in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, republish: republish
            )
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        } else { publication = [:] }
        if let publication {
            var publicationSkips = Self.publishFailureSkips(publication, changed: Set(committedSnapshots.keys))
            if let omissions = skippedSnapshotGroups["faces"], let failure = publicationSkips["faces"] {
                publicationSkips["faces"] = omissions + "; " + failure
            }
            skippedSnapshotGroups.merge(publicationSkips) { _, publish in publish }
        }
        if publication == nil || !sync.bridge.speaksToPhone {
            attemptedSnapshotGroups.formIntersection(skippedSnapshotGroups.keys)
        }
        if let faceInputs, skippedSnapshotGroups["faces"] == nil, !Task.isCancelled,
           lifecycleGeneration == snapshotLifecycleGeneration, isActive, let digest = snapshotFileDigests[Self.facesSnapshotFilename] {
            Self.lastFaceBuild = (snapshotDir, lifecycleGeneration, faceInputs, digest)
        }
        let currentSkips = skippedSnapshotGroups
        let currentAttempts = attemptedSnapshotGroups
        let unresolvedSnapshotGroups = await MobileSnapshotBuilder.shared.build {
            Self.updateSnapshotSkipState(
                currentSkips: currentSkips, attemptedGroups: currentAttempts,
                dataRoot: PersistenceCore.defaultDataRoot()
            )
        }
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
        if unresolvedSnapshotGroups.isEmpty {
            let questionsFailure = await sync.needsUser.failure
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
            syncError = questionsFailure.map { "Desk questions remain owed: " + $0 }
        } else {
            let messages = NAMobileSnapshotGroup.stalenessMessages(unresolvedSnapshotGroups)
            syncError = messages.keys.sorted().first.flatMap { messages[$0] }
                ?? "iPhone updates could not be prepared. The last received data is still available. Open Connection in Settings to check the Mac link."
        }
        committedSnapshots = [:]
        if let stalenessMarker = await MobileSnapshotBuilder.shared.build({
            Self.snapshotStalenessMarkerData(unresolvedGroups: unresolvedSnapshotGroups)
        }) {
            var markerAttempts = Set<String>()
            await writeSnapshot(.built(stalenessMarker), to: Self.snapshotStalenessFilename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                changed: &committedSnapshots, skipped: &skippedSnapshotGroups, attempted: &markerAttempts)
        }
        if !committedSnapshots.isEmpty {
            await publishChangedSnapshots(
                committedSnapshots,
                in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration
            )
        }
    }

    @discardableResult
    private func publishChangedSnapshots(
        _ committed: [String: SnapshotCommit],
        in snapshotDir: URL,
        lifecycleGeneration: UInt64, republish: Bool = false
    ) async -> [NAMobileSnapshotGroup: DeviceSyncError]? {
        let changedFilenames = Set(committed.keys)
        let groups = republish ? Set(NAMobileSnapshotGroup.allCases) : NAMobileSnapshotGroup.groups(containingAny: changedFilenames)
        let failures = await sync.bridge.publishMobileSnapshotStatus(
            groups: groups,
            snapshotDirectory: snapshotDir,
            committed: committed.mapValues { $0.bytes },
            shouldPublish: { self.snapshotLifecycleGeneration == lifecycleGeneration && self.isActive }
        )
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return nil }
        if republish { sync.bridge.notePublication(failures) }
        if let failures {
            for filename in groups.subtracting(failures.keys).flatMap(\.filenames) {
                guard var digest = committed[filename]?.digest else { continue }
                digest.publicationConfirmed = true
                snapshotFileDigests[filename] = digest
            }
            if !failures.isEmpty {
                let messages = NAMobileSnapshotGroup.stalenessMessages(Self.publishFailureSkips(failures, changed: changedFilenames))
                syncError = messages.keys.sorted().first.flatMap { messages[$0] }
            }
        }
        await saveSnapshotDigests()
        return failures
    }

    nonisolated static func publishFailureSkips(_ failures: [NAMobileSnapshotGroup: DeviceSyncError],
                                                changed: Set<String>) -> [String: String] {
        var skips: [String: String] = [:]
        for (group, reason) in failures {
            let kind: SnapshotSkipReason = reason.isSupersededStatusWrite ? .supersededPublication : .failure
            for filename in group.filenames where changed.contains(filename) {
                let page = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
                skips[page] = "publish failed (\(group.rawValue)): \(reason.localizedDescription)"
                skips[snapshotSkipReasonKey(page)] = kind.rawValue
                skips["_message.\(page)"] = NAMobileSnapshotGroup.stalePageMessage(page, recovery: reason.snapshotRecoveryMessage)
            }
        }
        return skips
    }

    private nonisolated static let revisionedSnapshotFiles: Set<String> = [
        "approvals.json", "inbox.json", "memory_proposals.json"
    ]

    nonisolated static func revisionedSnapshotData(_ data: Data, revision: Double) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["revision": revision,
            "value": JSONSerialization.jsonObject(with: data)], options: [.sortedKeys])
    }

    nonisolated static func revisionedSnapshotData(_ data: Data, after committed: Data?, readRevision: Double,
                                                   rebuilding: Bool) throws -> Data {
        guard let committed else { return try revisionedSnapshotData(data, revision: readRevision) }
        let prior: Double
        do {
            guard let revision = (try JSONSerialization.jsonObject(with: committed) as? [String: Any])?["revision"] as? Double else {
                throw CocoaError(.fileReadCorruptFile)
            }
            prior = revision
        } catch {
            if rebuilding { return try revisionedSnapshotData(data, revision: readRevision) }
            throw error
        }
        let kept = try revisionedSnapshotData(data, revision: prior)
        return try kept == committed ? kept : revisionedSnapshotData(data, revision: max(readRevision, prior + 0.001))
    }

    func writeSnapshotData(
        _ data: Data,
        to filename: String,
        in snapshotDir: URL,
        lifecycleGeneration expectedLifecycleGeneration: UInt64,
        readRevision: Double,
        alreadyWireBytes: Bool = false,
        rebuilding: Bool = false
    ) async -> SnapshotFileWriteResult {
        var data = data
        if let cap = Self.rowFileByteCaps[filename] {
            let bounded = await MobileSnapshotBuilder.shared.build { [data] in Self.newestRows(data, maxBytes: cap) }
            if bounded.dropped > 0 {
                nativeLog("[MacSyncEngine] %@ over %d bytes — kept the newest rows, dropped %d", filename, cap, bounded.dropped)
            }
            data = bounded.data
        }
        if !alreadyWireBytes || Self.rowFileByteCaps[filename] != nil {
            do {
                data = try await MobileSnapshotBuilder.shared.build { [data] in
                    try MobileSnapshotBuilder.wireBytes(data)
                }
            } catch { return .failed("Snapshot state could not be compared: \(error.localizedDescription)") }
        }
        let digest = await MobileSnapshotBuilder.shared.build { [data] in MacSyncSnapshotIntegrity.digest(data) }
        guard expectedLifecycleGeneration == snapshotLifecycleGeneration, isActive else { return .unchanged }
        let url = snapshotDir.appendingPathComponent(filename)
        if let prior = snapshotFileDigests[filename], prior.payload == digest, prior.publicationConfirmed == true { return .unchanged }
        if Self.revisionedSnapshotFiles.contains(filename) {
            do {
                data = try await VolumeIO.run { [data, url] in
                    let committed: Data?
                    do { committed = try VolumeIO.contents(of: url) }
                    catch {
                        guard Self.isNoSuchFileError(error) || rebuilding else { throw error }
                        committed = nil
                    }
                    return try Self.revisionedSnapshotData(data, after: committed, readRevision: readRevision, rebuilding: rebuilding)
                }
            } catch { return .failed("its committed revision could not be read: \(error.localizedDescription)") }
        }
        let wireDigest = await MobileSnapshotBuilder.shared.build { [data] in MacSyncSnapshotIntegrity.digest(data) }
        do {
            let equal = try await VolumeIO.run { [data] in
                do { return try VolumeIO.contents(of: url) == data }
                catch { if Self.isNoSuchFileError(error) { return false }; throw error }
            }
            guard expectedLifecycleGeneration == snapshotLifecycleGeneration, isActive else { return .unchanged }
            if equal {
                snapshotFileDigests.removeValue(forKey: filename)
                return .changed(data, SnapshotFileDigest(payload: digest, wire: wireDigest))
            }
        } catch {
            nativeLog("[MacSyncEngine] Rebuilding unreadable snapshot %@: %@", filename, error.localizedDescription)
        }
        guard expectedLifecycleGeneration == snapshotLifecycleGeneration, isActive, !Task.isCancelled else { return .unchanged }
        snapshotFileDigests.removeValue(forKey: filename)
        let writeResult = await VolumeIO.result { [data, url] in
            Self.coordinatedWriteReturningError(data: data, to: url)
        }
        let writeError: String?
        switch writeResult {
        case .success(let error): writeError = error
        case .failure(let error): writeError = "Snapshot commit is unverified: \(error.localizedDescription). Reconcile this file before publishing."
        }
        guard expectedLifecycleGeneration == snapshotLifecycleGeneration,
              isActive else {
            await saveSnapshotDigests()
            return .unchanged
        }
        if let writeError {
            await saveSnapshotDigests()
            syncError = "Snapshot write failed for \(filename): \(writeError)"
            return .failed(writeError)
        }
        return .changed(data, SnapshotFileDigest(payload: digest, wire: wireDigest))
    }

    nonisolated static let rowFileByteCaps: [String: Int] = [
        "sessions.json": 1_048_576,
    ]

    nonisolated static func newestRows(_ data: Data, maxBytes: Int) -> (data: Data, dropped: Int) {
        guard data.count > maxBytes,
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return (data, 0) }
        func stamp(_ row: Any) -> String {
            let object = row as? [String: Any]
            return object?["updatedAt"] as? String ?? object?["createdAt"] as? String ?? ""
        }
        let newestFirst = rows.indices.sorted { stamp(rows[$0]) > stamp(rows[$1]) }
        guard let bounded = try? EncodedPrefix.largestPrefix(
            count: max(0, rows.count - 1), maximumEncodedBytes: maxBytes,
            encode: { count in
                let kept = Set(newestFirst.prefix(count))
                return try JSONSerialization.data(withJSONObject: rows.indices.filter(kept.contains).map { rows[$0] },
                                                  options: [.sortedKeys])
            }
        ) else { return (data, 0) }
        return (bounded.data, rows.count - bounded.included)
    }

    nonisolated static func digestsPrunedToExistingFiles(_ digests: [String: SnapshotFileDigest], in dir: URL) -> [String: SnapshotFileDigest] {
        digests.filter { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.key).path) }
    }
}
