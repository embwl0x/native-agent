import Foundation
import Synchronization
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TelegramUpdateInbox+Pruning.swift` | Bounded pruning of terminal claims with revision and index checks. |

extension TelegramUpdateInbox {
    private struct PruneSnapshot: Sendable, Equatable {
        let index: SnapshotTailOpLog.FileStamp
        let directory: SnapshotTailOpLog.FileStamp
        let life: String
        let unsettled: Set<String>
    }

    private struct PruneClaimMeta: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp
        let life: String
        let updatedAt: String
        let runIDs: Set<String>
        let isSettled: Bool
    }

    private static let pruneState = Mutex<[URL: PruneSnapshot]>([:])
    private static let pruneClaims = Mutex<[URL: [Int: PruneClaimMeta]]>([:])

    func pruneTerminalClaims(dataRoot: URL) async {
        do {
            let key = indexPath.standardizedFileURL
            let dirKey = directory.standardizedFileURL
            let preIndex = SnapshotTailOpLog.fileStamp(key)
            let preDir = SnapshotTailOpLog.fileStamp(dirKey)
            if let preIndex, case .present = preIndex, let preDir, case .present = preDir {
                let life = try DataRootLife.current(in: dataRoot)
                let unsettled = try CodexCompletionReadout.unsettledAnswerRuns(
                    configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot), dataRoot: dataRoot)
                let candidate = PruneSnapshot(index: preIndex, directory: preDir, life: life, unsettled: unsettled)
                if Self.pruneState.withLock({ $0[key] }) == candidate { return }
            }
            try await SwiftNativePersistenceCore.withFileLock(indexPath) {
                try await pruneTerminalClaimsLocked(dataRoot: dataRoot)
            }
        } catch {
            nativeLog("Telegram claim retention failed at %@: %@", indexPath.path, error.localizedDescription)
        }
    }

    private func pruneTerminalClaimsLocked(dataRoot: URL) async throws {
        let keep = 256
        let key = indexPath.standardizedFileURL
        let dirKey = directory.standardizedFileURL
        let indexBefore = SnapshotTailOpLog.fileStamp(key)
        let dirBefore = SnapshotTailOpLog.fileStamp(dirKey)
        var index = try await loadIndex()
        let life = try DataRootLife.current(in: dataRoot)
        let terminal = index.entries.values
            .filter { $0.phase == .completed || $0.phase == .failedBeforeAnswer }
        guard terminal.count > keep else {
            Self.pruneClaims.withLock { $0.removeValue(forKey: key) }
            if let indexBefore, case .present = indexBefore, let dirBefore, case .present = dirBefore,
               SnapshotTailOpLog.fileStamp(key) == indexBefore, SnapshotTailOpLog.fileStamp(dirKey) == dirBefore {
                let unsettled = try CodexCompletionReadout.unsettledAnswerRuns(
                    configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot), dataRoot: dataRoot)
                Self.pruneState.withLock { $0[key] = PruneSnapshot(index: indexBefore, directory: dirBefore, life: life, unsettled: unsettled) }
            } else {
                Self.pruneState.withLock { $0.removeValue(forKey: key) }
            }
            return
        }
        let referenced = try CodexCompletionReadout.unsettledAnswerRuns(
            configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot), dataRoot: dataRoot)
        var cached = Self.pruneClaims.withLock { $0[key] ?? [:] }
        var eligible: [(updateId: Int, meta: PruneClaimMeta)] = []
        for entry in terminal {
            let path = claimPath(updateId: entry.updateId)
            let stamp = SnapshotTailOpLog.fileStamp(path)
            if let stamp, case .present = stamp, let meta = cached[entry.updateId], meta.stamp == stamp, meta.life == life {
                if meta.runIDs.isDisjoint(with: referenced) { eligible.append((entry.updateId, meta)) }
                continue
            }
            do {
                let claim = try decodeClaim(at: path)
                let runIDs = Set(claim.settledAssistantRuns.keys).union([claim.assistantRunId, claim.assistantOriginRunId].compactMap { $0 })
                let meta = PruneClaimMeta(stamp: stamp ?? .absent, life: life, updatedAt: claim.updatedAt, runIDs: runIDs, isSettled: claim.isSettled)
                if let stamp, case .present = stamp, SnapshotTailOpLog.fileStamp(path) == stamp {
                    cached[entry.updateId] = meta
                } else {
                    cached.removeValue(forKey: entry.updateId)
                }
                if runIDs.isDisjoint(with: referenced) { eligible.append((entry.updateId, meta)) }
            } catch {
                cached.removeValue(forKey: entry.updateId)
                nativeLog("Telegram claim retention kept unreadable update %@: %@", String(entry.updateId), error.localizedDescription)
            }
        }
        eligible.sort { $0.meta.updatedAt < $1.meta.updatedAt }
        var changed = false
        var hadRemovalFailure = false
        for item in eligible.prefix(max(0, eligible.count - keep)) {
            guard item.meta.isSettled else { continue }
            let path = claimPath(updateId: item.updateId)
            do {
                try FileManager.default.removeItem(at: path)
                index.entries.removeValue(forKey: item.updateId)
                cached.removeValue(forKey: item.updateId)
                changed = true
            } catch {
                hadRemovalFailure = true
                nativeLog("Telegram claim retention could not remove %@: %@", path.path, error.localizedDescription)
            }
        }
        let liveIDs = Set(index.entries.keys)
        cached = cached.filter { liveIDs.contains($0.key) }
        Self.pruneClaims.withLock { $0[key] = cached }
        if changed {
            try await writeIndex(index)
            Self.pruneState.withLock { $0.removeValue(forKey: key) }
        } else if !hadRemovalFailure,
                  let indexBefore, case .present = indexBefore, let dirBefore, case .present = dirBefore,
                  SnapshotTailOpLog.fileStamp(key) == indexBefore, SnapshotTailOpLog.fileStamp(dirKey) == dirBefore {
            Self.pruneState.withLock { $0[key] = PruneSnapshot(index: indexBefore, directory: dirBefore, life: life, unsettled: referenced) }
        } else {
            Self.pruneState.withLock { $0.removeValue(forKey: key) }
        }
    }
}
