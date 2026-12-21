import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
import MacNerves
import DeskCore
// Blueprint: | `OffDiskBackupRunner.swift` | Give cadence the observed identity change and the newest verified capture, and report the settled copy to Doctor |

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
        let parent = port.offDiskBackupParent()
        let port = port
        do {
            let newest = try await VolumeIO.run(on: .archives) { try port.offDiskCopies(in: parent).newest?.capturedAt }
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
            return try await VolumeIO.run(on: .archives) { () -> String in
                guard FileManager.default.fileExists(atPath: parent.deletingLastPathComponent().path) else {
                    return "iCloud Drive is unavailable, so off-disk copies cannot be read"
                }
                let copies = try port.offDiskCopies(in: parent)
                guard let latest = copies.newest else { return copies.words }
                return copies.words + ", " + TrustBackupPersistence.cloudStatus(of: latest.url, archived: latest.identity != nil)
            }
        } catch {
            return "off-disk copies could not be read: \(error.localizedDescription)"
        }
    }

    static func currentReading(dataRoot: URL) async -> JSONValue {
        let manager = SenseCore.BackgroundLoopLifetimes.shared
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL,
              let runner = await manager.loopRunner(loopId: id) as? OffDiskBackupRunner,
              runner.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL,
              let state = await manager.status(only: id).first else {
            return .object(["status": .string("unavailable")])
        }
        var read: [String: JSONValue] = [
            "status": .string(state.executing ? "running" : state.running ? "idle" : "off"),
            "last_check_at": state.lastRun.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
            "last_capture_completed_at": state.lastSuccessfulWorkAt.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null
        ]
        if let error = state.lastError {
            read["last_error"] = .string(String(NativeAppSecretRedactor.redactText(error).prefix(500)))
        } else if case .skipped(let reason, _, let kind) = state.lastOutcome {
            read["last_skip"] = .string(String(NativeAppSecretRedactor.redactText(kind.words(reason)).prefix(300)))
        }
        guard let latest = TrustBackupPersistence.lastVerifiedOffDisk(in: runner.port.offDiskBackupParent()) else {
            read["last_verified_this_launch"] = .null
            return .object(read)
        }
        read["last_verified_this_launch"] = .string(latest.url.lastPathComponent)
        read["captured_at"] = .string(NativeTimestampFormat.fractionalZulu(latest.capturedAt))
        do {
            let cloud = try await VolumeIO.run {
                TrustBackupPersistence.cloudStatus(of: latest.url, archived: latest.identity != nil)
            }
            read["sync"] = .string(cloud)
        } catch {
            read["sync"] = .string("unavailable")
        }
        if let identity = latest.identity {
            do {
                let changed = try await runner.identityChangedAt(covered: identity, observedAt: Date())
                read["identity_changed_since_capture"] = .bool(changed != nil)
            } catch {
                read["identity_changed_since_capture"] = .null
            }
        }
        return .object(read)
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
            let drive = try await VolumeIO.run(on: .archives) { () -> (available: Bool, copies: OffDiskCopyReading?) in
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
                let change = try await identityChangedAt(covered: drive.copies?.newest?.identity, observedAt: now)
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

    private func identityChangedAt(covered: String?, observedAt: Date) async throws -> Date? {
        let storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        if let covered {
            let parts = try await storage.selfInMind()
            return try TrustBackupPersistence.offDiskIdentity(in: dataRoot, parts: parts) == covered ? nil : observedAt
        }
        let profile = dataRoot.appendingPathComponent("memory/profile.json")
        let profileAt = try FileManager.default.fileExists(atPath: profile.path)
            ? profile.resolvingSymlinksInPath().resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate : nil
        let selfAt = try await storage.selfLastChangedAt()
            .flatMap { NativeTimestampFormat.parseISO8601FractionalFirst($0) }
        return [profileAt, selfAt].compactMap { $0 }.max()
    }
}
