import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
import MacNerves
import DeskCore
// Blueprint: | `OffDiskBackupRunner.swift` | The daily rhythm: gives cadence the observed identity change and the newest sound copy off this Mac, has the one writer make the next, and reads the same standing to Doctor and the app |

let backupCadenceRepairStep = "Repair or restore the backup-cadence part."

struct OffDiskBackupRunner: EventDeadlineLoopRunner {
    let port: any MaintenanceBackgroundWorkPort
    let period: TimeInterval
    var wake: OrganWake { .every(period) }
    let dataRoot: URL

    static let id = "offdisk_backup"
    var loopId: String { Self.id }
    var reconcileBeforeDeadline: Bool { true }
    var needsAgent: Bool { true }

    func physiologyEvents() -> AsyncStream<Void> {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else {
            return EventDeadlinePhysiology.storeAndFileEvents(paths: [])
        }
        return EventDeadlinePhysiology.storeAndFileEvents(
            paths: [dataRoot.appendingPathComponent("memory/profile.json"), dataRoot.appendingPathComponent(".onboarded"),
                dataRoot.appendingPathComponent("onboarding", isDirectory: true)],
            notifications: [SelfInMind.changed],
            loopId: loopId
        )
    }

    private var onboarded: Bool { NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot) }

    func nextMeaningfulDeadline(after now: Date) async -> Date? {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL, onboarded else { return nil }
        let root = dataRoot
        do {
            let newest = try await VolumeIO.run(on: .copies) { try CopyShelf.newestOffThisMac(root)?.copy?.at }
            return try await port.backupDeadline(dataRoot: dataRoot, input: .object([
                "kind": .string("deadline"), "now": .double(now.timeIntervalSince1970),
                "newest": newest.map { .double($0.timeIntervalSince1970) } ?? .null, "interval": .double(period)
            ])).map { Date(timeIntervalSince1970: $0) }
        } catch where Task.isCancelled || error is CancellationError {
            return nil
        } catch let error as PartCallError {
            await recordDeadlineFailure(cadenceFailure(error, operation: "deadline"))
            return nil
        } catch {
            nativeLog("offdisk_backup: deadline unavailable: %@", error.localizedDescription)
            await recordDeadlineFailure(.failed(error: "off-disk backup failed: \(error.localizedDescription)"))
            return nil
        }
    }

    private func recordDeadlineFailure(_ outcome: LoopTickOutcome) async {
        await settle {
            await SenseCore.BackgroundLoopLifetimes.shared.recordOutOfBandOutcome(loopId: loopId, outcome: outcome)
        }
    }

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

    private static func observation(dataRoot: URL) async -> (runner: Self, state: LoopStatus, loop: SystemInfo.BackupLoop)? {
        let manager = SenseCore.BackgroundLoopLifetimes.shared
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL,
              let runner = await manager.loopRunner(loopId: id) as? OffDiskBackupRunner,
              runner.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL,
              let state = await manager.status(only: id).first else { return nil }
        var loop = SystemInfo.BackupLoop(status: state.executing ? "running" : state.running ? "idle" : "off")
        loop.checkStartedAt = state.executionStartedAt.map { NativeTimestampFormat.plainZulu($0) }
        loop.lastCaptureCompletedAt = state.lastSuccessfulWorkAt.map { NativeTimestampFormat.plainZulu($0) }
        return (runner, state, loop)
    }

    static func currentReading(dataRoot: URL) async -> BackupReading {
        guard let (runner, state, loop) = await observation(dataRoot: dataRoot) else { return BackupReading(status: "unavailable") }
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
            if let identity = newest.copy?.receipt?.identitySHA256 {
                do { read.identityChangedSinceCapture = try await runner.identityChangedAt(covered: identity, observedAt: Date()) != nil }
                catch { read.identityChangedSinceCapture = nil }
            }
        } catch {
            read.standing = "unavailable: " + error.localizedDescription
        }
        return read
    }

    private func cadenceFailure(_ error: any Error, operation: String, captured: String? = nil) -> LoopTickOutcome {
        let cause = "off-disk backup failed: backup-cadence part failed (\(operation)). "
            + backupCadenceRepairStep + " Error: \(error.localizedDescription)" + (captured.map { "; " + $0 } ?? "")
        nativeLog("offdisk_backup: %@", cause)
        return .failed(error: cause)
    }

    func tickOutcome() async -> LoopTickOutcome {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else {
            return .skipped(reason: "alternate data root")
        }
        let root = dataRoot
        var captured = "copies off this Mac were not read"
        do {
            let newestCopy = try await VolumeIO.run(on: .copies) { try CopyShelf.newestOffThisMac(root) }
            guard !Task.isCancelled else { return .skipped(reason: "canceled") }
            guard let newestCopy else {
                return .skipped(reason: CopyWords.driveOff, kind: .unavailable)
            }
            captured = newestCopy.words
            let now = Date()
            let newest = newestCopy.copy?.at
            let identity: JSONValue
            do {
                let change = try await identityChangedAt(covered: newestCopy.copy?.receipt?.identitySHA256, observedAt: now)
                identity = .object(["status": .string("available"),
                    "changedAt": change.map { .double($0.timeIntervalSince1970) } ?? .null])
            } catch {
                identity = .object(["status": .string("unavailable"), "error": .string(error.localizedDescription)])
            }
            let selected = try await port.backupTrigger(dataRoot: dataRoot, input: .object([
                "kind": .string("trigger"), "now": .double(now.timeIntervalSince1970),
                "newest": newest.map { .double($0.timeIntervalSince1970) } ?? .null, "identity": identity
            ]))
            if selected == .current {
                return .skipped(reason: "\(captured) is current")
            }
            let trigger = selected.rawValue
            let copy = try await CopyMaker.make(reason: "daily copy (\(trigger))", root: root, serving: .upkeep, now: now)
            nativeLog("offdisk_backup: wrote %@ (%@)", copy.url.path, trigger)
            return .completed(result: "newest copy off this Mac \(copy.id), captured \(NativeTimestampFormat.plainZulu(now)) (\(trigger))")
        } catch let error as CopyRetentionFailure {
            nativeLog("offdisk_backup: retention failed: %@", error.localizedDescription)
            return .failed(error: "off-disk retention failed: \(error.localizedDescription)")
        } catch where Task.isCancelled || error is CancellationError {
            return .skipped(reason: "canceled")
        } catch let error as PartCallError {
            return cadenceFailure(error, operation: "trigger", captured: captured)
        } catch {
            nativeLog("offdisk_backup: FAILED — Agent has no fresh off-disk copy: %@", String(describing: error))
            return .failed(error: "off-disk backup failed: \(error.localizedDescription); \(captured)")
        }
    }

    private func identityChangedAt(covered: String?, observedAt: Date) async throws -> Date? {
        let storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        if let covered {
            let parts = try await storage.selfInMind()
            return try CopyArchive.identity(in: dataRoot, parts: parts) == covered ? nil : observedAt
        }
        let profile = dataRoot.appendingPathComponent("memory/profile.json")
        let profileAt = try FileManager.default.fileExists(atPath: profile.path)
            ? profile.resolvingSymlinksInPath().resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate : nil
        let selfAt = try await storage.selfLastChangedAt()
            .flatMap { NativeTimestampFormat.parseISO8601FractionalFirst($0) }
        return [profileAt, selfAt].compactMap { $0 }.max()
    }
}
