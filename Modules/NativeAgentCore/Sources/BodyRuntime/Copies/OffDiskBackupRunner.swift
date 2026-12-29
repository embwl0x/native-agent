import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import PersistenceCore
import MacNerves
// Blueprint: | `OffDiskBackupRunner.swift` | The monthly copy: checks publication at launch and daily, asks cadence about the newest usable capture, has the one writer make it, and reads the same standing to Doctor and the app |

let backupCadenceRepairStep = "Repair or restore the backup-cadence part."

struct OffDiskBackupRunner: LoopRunner {
    let port: any MaintenanceBackgroundWorkPort
    let dataRoot: URL

    static let id = "offdisk_backup"
    var loopId: String { Self.id }
    var wake: OrganWake { .every(24 * 60 * 60) }
    var needsAgent: Bool { true }

    func doctorEvidence() async -> String? {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else { return nil }
        let root = dataRoot
        do {
            return try await VolumeIO.run(on: .copies) {
                try CopyShelf.newestOffThisMac(root)?.words ?? CopyWords.driveOff
            }
        } catch {
            return "copies off this Mac could not be read: \(error.localizedDescription)"
        }
    }

    static func activity(dataRoot: URL) async -> SystemInfo.BackupLoop {
        await observation(dataRoot: dataRoot)?.loop ?? SystemInfo.BackupLoop(status: "unavailable")
    }

    private static func observation(dataRoot: URL) async -> (state: LoopStatus, loop: SystemInfo.BackupLoop)? {
        let manager = SenseCore.BackgroundLoopLifetimes.shared
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL,
              let runner = await manager.loopRunner(loopId: id) as? OffDiskBackupRunner,
              runner.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL,
              let state = await manager.status(only: id).first else { return nil }
        var loop = SystemInfo.BackupLoop(status: state.executing ? "running" : state.running ? "idle" : "off")
        loop.checkStartedAt = state.executionStartedAt.map { NativeTimestampFormat.plainZulu($0) }
        loop.lastCaptureCompletedAt = state.lastSuccessfulWorkAt.map { NativeTimestampFormat.plainZulu($0) }
        return (state, loop)
    }

    static func currentReading(dataRoot: URL) async -> BackupReading {
        guard let (state, loop) = await observation(dataRoot: dataRoot) else { return BackupReading(status: "unavailable") }
        var read = BackupReading(status: loop.status)
        read.lastCheckAt = state.lastRun.map { NativeTimestampFormat.plainZulu($0) }
        read.lastCaptureCompletedAt = loop.lastCaptureCompletedAt
        if let error = state.lastError {
            read.lastError = String(NativeAppSecretRedactor.redactText(error).prefix(500))
        } else if case .skipped(let reason, _, let kind) = state.lastOutcome {
            read.lastSkip = String(NativeAppSecretRedactor.redactText(kind.words(reason)).prefix(300))
        }
        do {
            guard let newest = try await VolumeIO.run(on: .copies, { try CopyShelf.newestOffThisMac(dataRoot) }) else {
                read.standing = CopyWords.driveOff
                return read
            }
            read.lastCopy = newest.copy?.id
            read.capturedAt = newest.copy.map { NativeTimestampFormat.fractionalZulu($0.at) }
            read.standing = newest.standing?.words ?? newest.words
            read.verifiedThisLaunch = newest.standing?.verified == true
        } catch {
            read.standing = "unavailable: " + error.localizedDescription
        }
        return read
    }

    static func atLaunch(_ root: URL) async {
        do {
            switch try await CopyMaker.reconcile(root: root) {
            case .pending(let why), .retirementFailed(let why): nativeLog("[copies] %@", why)
            case nil: break
            }
        } catch { nativeLog("[copies] upload check failed: %@", error.localizedDescription) }
    }

    func tickOutcome() async -> LoopTickOutcome {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else {
            return .skipped(reason: "alternate data root")
        }
        let root = dataRoot
        var captured = "copies off this Mac were not read"
        do {
            let check = try await CopyMaker.reconcile(root: root)
            if case .pending(let reason) = check { return .skipped(reason: reason) }
            guard let newest = try await VolumeIO.run(on: .copies, { try CopyShelf.newestOffThisMac(root) }) else {
                return .skipped(reason: CopyWords.driveOff, kind: .unavailable)
            }
            captured = newest.words
            let now = Date()
            guard try await port.copyIsDue(dataRoot: root, input: .object([
                "now": .double(now.timeIntervalSince1970),
                "newest": newest.copy.map { .double($0.at.timeIntervalSince1970) } ?? .null
            ])) else {
                if case .retirementFailed(let why) = check { return .failed(error: why) }
                return .skipped(reason: "\(captured) is current")
            }
            let copy = try await CopyMaker.make(reason: "monthly copy", root: root, serving: .upkeep, now: now)
            nativeLog("offdisk_backup: wrote %@", copy.url.path)
            if case .retirementFailed(let why) = check { return .failed(error: "I made \(copy.id). " + why) }
            return .completed(result: "copy \(copy.id) ready for iCloud, captured \(NativeTimestampFormat.plainZulu(now))")
        } catch is CopyMaker.EmptyHistory {
            return .skipped(reason: "I’ll make my first monthly copy once I have a chat or a memory.")
        } catch let error as CopyPublicationFailure {
            nativeLog("offdisk_backup: publication failed: %@", error.localizedDescription)
            return .failed(error: "off-disk publication failed: \(error.localizedDescription)")
        } catch where Task.isCancelled || error is CancellationError {
            return .skipped(reason: "canceled")
        } catch let error as PartCallError {
            let cause = "off-disk backup failed: backup-cadence part failed. \(backupCadenceRepairStep) Error: \(error.localizedDescription); \(captured)"
            nativeLog("offdisk_backup: %@", cause)
            return .failed(error: cause)
        } catch {
            nativeLog("offdisk_backup: FAILED — Agent has no fresh off-disk copy: %@", String(describing: error))
            return .failed(error: "off-disk backup failed: \(error.localizedDescription); \(captured)")
        }
    }
}
