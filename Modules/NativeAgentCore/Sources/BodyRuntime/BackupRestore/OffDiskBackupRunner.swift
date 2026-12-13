import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
import MacNerves
import DeskCore
// Blueprint: | `OffDiskBackupRunner.swift` | Read backup deadlines, copy to protected off-disk storage and give Doctor the verified copies' evidence |

let backupCadenceRepairStep = "Repair or restore the backup-cadence part."

struct OffDiskBackupRunner: EventDeadlineLoopRunner {
    let port: any MaintenanceBackgroundWorkPort
    let period: TimeInterval
    var wake: OrganWake { .every(period) }
    let dataRoot: URL

    var loopId: String { "offdisk_backup" }
    var needsAgent: Bool { true }

    func physiologyEvents() -> AsyncStream<Void> {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else {
            return EventDeadlinePhysiology.storeAndFileEvents(paths: [])
        }
        let personaRoot = PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        let identityFiles: [URL]
        do {
            identityFiles = try FileManager.default.contentsOfDirectory(
                at: personaRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                .filter { !$0.lastPathComponent.hasSuffix(".lock") }
        } catch CocoaError.fileReadNoSuchFile {
            identityFiles = []
        } catch {
            let cause = """
                Off-disk backup source watches are incompletely armed at \(personaRoot.path): \(error.localizedDescription). Repair persona directory access \
                and reopen NativeAgent to rearm its child watches; the parent watch remains active.
                """
            Task { await BackgroundLoopLifetimes.shared.recordOutOfBandOutcome(loopId: loopId, outcome: .failed(error: cause)) }
            identityFiles = []
        }
        return EventDeadlinePhysiology.storeAndFileEvents(
            paths: [personaRoot, dataRoot.appendingPathComponent("memory/profile.json"), dataRoot.appendingPathComponent(".onboarded"),
                dataRoot.appendingPathComponent("onboarding", isDirectory: true)] + identityFiles,
            loopId: loopId
        )
    }

    private var onboarded: Bool { NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot) }

    func nextMeaningfulDeadline(after now: Date) async -> Date? {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL, onboarded else { return nil }
        let parent = port.offDiskBackupParent()
        let port = port
        do {
            let newest = try await VolumeIO.run { try port.offDiskCopies(in: parent).newest?.capturedAt }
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
        let parent = port.offDiskBackupParent()
        let port = port
        do {
            return try await VolumeIO.run { () -> String in
                guard FileManager.default.fileExists(atPath: parent.deletingLastPathComponent().path) else {
                    return "iCloud Drive is unavailable, so off-disk copies cannot be read"
                }
                return try port.offDiskCopies(in: parent).words
            }
        } catch {
            return "off-disk copies could not be read: \(error.localizedDescription)"
        }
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
        let parent = port.offDiskBackupParent()
        let port = port
        var captured = "verified off-disk copies were not read"
        do {
            let drive = try await VolumeIO.run { () -> (available: Bool, copies: OffDiskCopyReading?) in
                guard FileManager.default.fileExists(atPath: parent.deletingLastPathComponent().path) else { return (false, nil) }
                return (true, try port.offDiskCopies(in: parent))
            }
            guard !Task.isCancelled else { return .skipped(reason: "canceled") }
            guard drive.available else {
                return .skipped(reason: "iCloud Drive is off — no off-disk backup", kind: .unavailable)
            }
            captured = drive.copies?.words ?? captured
            let now = Date()
            let newest = drive.copies?.newest?.capturedAt
            let identity: JSONValue
            do {
                identity = .object(["status": .string("available"),
                    "changedAt": try identityChangedAt().map { .double($0.timeIntervalSince1970) } ?? .null])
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
            let folder = try await port.createOffDiskBackup(
                reason: "automatic off-disk backup (\(trigger))",
                dataRoot: dataRoot,
                parent: parent,
                now: now
            )
            nativeLog("offdisk_backup: wrote %@ (%@)", folder.path, trigger)
            return .completed(result: """
                newest verified off-disk copy \(folder.lastPathComponent), captured \(ISO8601DateFormatter().string(from: now)) (\(trigger))
                """)
        } catch let error as OffDiskRetentionFailure {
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

    private func identityChangedAt() throws -> Date? {
        let fm = FileManager.default
        let personaRoot = PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        guard fm.fileExists(atPath: personaRoot.appendingPathComponent("SOUL.md").path) else {
            throw NSError(domain: "NativeAgentBackup", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Live persona root has no SOUL.md: \(personaRoot.path)",
            ])
        }
        var files = try fm.contentsOfDirectory(
            at: personaRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ).filter { !$0.lastPathComponent.hasSuffix(".lock") }
        let profile = dataRoot.appendingPathComponent("memory/profile.json")
        if fm.fileExists(atPath: profile.path) { files.append(profile) }
        return try files.compactMap { url -> Date? in
            let values = try url.resolvingSymlinksInPath()
                .resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            return values.isRegularFile == true ? values.contentModificationDate : nil
        }.max()
    }
}
