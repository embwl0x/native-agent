import Foundation
import Darwin
import Synchronization
import NativeAgentShared
import PersistenceCore
import SenseCore
import MacNerves
import DeskCore
import MindCore
// Blueprint: | `TrustBackupPersistence+Restore.swift` | Validate before intent; keep the safety backup while live data still matches it; check, inspect and read everything while staged; checkpoint each scope just before its first mutation; unknown history stays unknown; go forward, never back. |

actor RestoreExclusion {
    private var activeDataRoots: Set<String> = []

    func acquire(dataRoot: URL) -> Bool {
        activeDataRoots.insert(dataRoot.standardizedFileURL.path).inserted
    }

    func release(dataRoot: URL) {
        activeDataRoots.remove(dataRoot.standardizedFileURL.path)
    }
}

let nativeBackupRestoreCoordinator = RestoreExclusion()

struct NativeBackupRestoreIntent: Codable, Sendable {
    enum State: String, Codable, Sendable {
        case staged
        case applying
    }

    let transactionID: UUID
    let targetID: String
    let targetManifestSHA256: String
    var safetyBackupID: String?
    var safetyManifestSHA256: String?
    let stagedAt: String
    var state: State
    var begun: [String]?
    let personaRoot: String?

    func mayHaveBegun(_ scope: String) -> Bool {
        state == .applying && begun?.contains(scope) != false
    }
}

final class RestoreCheckpoint: Sendable {
    private let intent: Mutex<NativeBackupRestoreIntent>
    private let path: URL

    init(_ intent: NativeBackupRestoreIntent, at path: URL) {
        self.intent = Mutex(intent)
        self.path = path
    }

    func begin(_ scope: String) throws {
        try intent.withLock { intent in
            guard intent.state == .staged || intent.begun != nil, intent.begun?.contains(scope) != true else { return }
            var next = intent
            next.state = .applying
            next.begun = (next.begun ?? []) + [scope]
            try TrustBackupPersistence.writeRestoreIntent(next, to: path)
            intent = next
        }
    }
}

extension TrustBackupPersistence {
    public static func restoreBackup(id: String, dataRoot root: URL) async throws -> BackupRestoreResult {
        guard await nativeBackupRestoreCoordinator.acquire(dataRoot: root) else {
            throw NSError(domain: "NativeAgentBackup", code: 409, userInfo: [
                NSLocalizedDescriptionKey: "Another backup restore is already in progress for this data root."
            ])
        }

        do {
            let result = try await restoreBackupAfterAcquiringLock(id: id, dataRoot: root)
            await nativeBackupRestoreCoordinator.release(dataRoot: root)
            return result
        } catch {
            await nativeBackupRestoreCoordinator.release(dataRoot: root)
            throw error
        }
    }

    private static func restoreBackupAfterAcquiringLock(
        id: String,
        dataRoot root: URL
    ) async throws -> BackupRestoreResult {
        let snapshot: NativeValidatedBackupSnapshot
        do {
            snapshot = try Self.validateBackupSnapshot(id: id, dataRoot: root)
            _ = try await DurableFiles.withFileLock(DataRootPaths.chatSessionIndex(in: root)) {
                try Self.requiredTranscriptGenerationFloor(in: root)
            }
        } catch {
            throw NSError(domain: "NativeAgentBackup", code: 422, userInfo: [
                NSLocalizedDescriptionKey: """
                    Backup source, integrity, persona, authority, session state or current transcript floor is invalid; no restore was staged or \
                    current data changed: \(error.localizedDescription)
                    """,
                NSUnderlyingErrorKey: error,
            ])
        }
        let intentPath = Self.backupRestoreIntentPath(dataRoot: root)
        guard try !Self.pathEntryExists(intentPath) else {
            throw NSError(domain: "NativeAgentBackup", code: 409, userInfo: [
                NSLocalizedDescriptionKey: "A staged backup restore already exists. Restart NativeAgent to finish it before staging another restore."
            ])
        }

        let intent = NativeBackupRestoreIntent(
            transactionID: UUID(),
            targetID: snapshot.id,
            targetManifestSHA256: snapshot.manifestSHA256,
            safetyBackupID: nil,
            safetyManifestSHA256: nil,
            stagedAt: NativeTimestampFormat.plainZulu(Date()),
            state: .staged,
            personaRoot: snapshot.personaRoot.path
        )
        do {
            try Self.writeRestoreIntent(intent, to: intentPath)
        } catch {
            throw NSError(domain: "NativeAgentBackup", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "Restore intent could not be made durable. Current data was not changed: \(error.localizedDescription)",
                NSUnderlyingErrorKey: error,
            ])
        }
        return BackupRestoreResult(
            id: id,
            restored: snapshot.copied,
            restoredAt: intent.stagedAt,
            requiresRestart: true
        )
    }

    public static func resumeStagedBackupRestoreAtLaunch(
        dataRoot root: URL
    ) async throws -> BackupRestoreResult? {
        let intentPath = Self.backupRestoreIntentPath(dataRoot: root)
        guard try Self.pathEntryExists(intentPath) else { return nil }

        let intent = try Self.readRestoreIntent(at: intentPath)
        let receiptPath = Self.restoreReceiptPath(intent, dataRoot: root)
        let result: BackupRestoreResult
        if intent.state == .applying, let receipt = try Self.completedRestoreReceipt(at: receiptPath) {
            result = receipt
        } else {
            result = try await Self.applyRestoreIntent(intent, at: intentPath, dataRoot: root)
            try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(result), to: receiptPath)
        }
        try await Self.tellRestored(result, transaction: intent.transactionID, dataRoot: root)
        try FileManager.default.removeItem(at: intentPath)
        return result
    }

    static func restoreReceiptPath(_ intent: NativeBackupRestoreIntent, dataRoot root: URL) -> URL {
        Self.backupRestoreIntentPath(dataRoot: root).deletingLastPathComponent()
            .appendingPathComponent("restore-receipt-\(intent.transactionID.uuidString).json")
    }

    private static func applyRestoreIntent(
        _ pendingIntent: NativeBackupRestoreIntent,
        at intentPath: URL,
        dataRoot root: URL
    ) async throws -> BackupRestoreResult {
        var intent = pendingIntent
        let personaRoot = intent.personaRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let target = try Self.validateBackupSnapshot(id: intent.targetID, dataRoot: root, personaRoot: personaRoot)
        guard target.manifestSHA256 == intent.targetManifestSHA256 else {
            throw Self.backupError(
                code: 422,
                "A staged restore backup changed after approval. NativeAgent preserved the intent and refused to start."
            )
        }

        if intent.state == .staged, try !Self.safetyBackupStillCurrent(intent, target: target, dataRoot: root) {
            do {
                let backup = try await Self.createBackup(reason: "before restore of \(target.id)", dataRoot: root)
                let kept = try Self.validateBackupSnapshot(id: backup.id, dataRoot: root, requireRestorableAuthority: false)
                intent.safetyBackupID = kept.id
                intent.safetyManifestSHA256 = kept.manifestSHA256
            } catch {
                throw Self.backupError(code: 500,
                    """
                        NativeAgent could not keep the life before restore of \(target.id). No current data was replaced. Tell the user: the backup \
                        could not be written: \(error.localizedDescription)
                        """)
            }
            try Self.writeRestoreIntent(intent, to: intentPath)
        }
        var notes: [String] = []
        let outcome = try await Self.applyBackupSnapshotPreservingEffectFences(
            target: target, intent: intent, checkpoint: RestoreCheckpoint(intent, at: intentPath), destinationRoot: root, notes: &notes)

        return BackupRestoreResult(
            id: target.id,
            restored: outcome.restored,
            restoredAt: NativeTimestampFormat.plainZulu(Date()),
            requiresRestart: false,
            notCarried: notes,
            kept: target.copied.filter { !outcome.restored.contains($0) },
            notKept: outcome.notKept
        )
    }

    private static func safetyBackupStillCurrent(
        _ intent: NativeBackupRestoreIntent, target: NativeValidatedBackupSnapshot, dataRoot root: URL
    ) throws -> Bool {
        guard let id = intent.safetyBackupID else { return false }
        let kept: NativeValidatedBackupSnapshot
        do { kept = try Self.validateBackupSnapshot(id: id, dataRoot: root, requireRestorableAuthority: false, personaRoot: target.personaRoot) }
        catch { return false }
        guard kept.manifestSHA256 == intent.safetyManifestSHA256, kept.reason == "before restore of \(target.id)" else { return false }
        return try Self.liveDataUnchanged(since: kept, dataRoot: root)
    }

    private static func completedRestoreReceipt(at path: URL) throws -> BackupRestoreResult? {
        do {
            try Self.requireRegularFile(path, maximumBytes: nil)
        } catch let error as CocoaError where error.isFileAbsent {
            return nil
        }
        do {
            return try JSONDecoder().decode(BackupRestoreResult.self, from: Data(contentsOf: path))
        } catch {
            throw Self.backupError(code: 422, "The restore receipt is unreadable. NativeAgent kept the restore intent. \(error.localizedDescription)")
        }
    }

    static func backupRestoreIntentPath(dataRoot root: URL) -> URL {
        root.appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("restore-intent.json")
    }

    static func readRestoreIntent(at path: URL) throws -> NativeBackupRestoreIntent {
        try Self.requireRegularFile(path, maximumBytes: 16 * 1024 * 1024)
        do {
            return try JSONDecoder.nativeAgent.decode(
                NativeBackupRestoreIntent.self,
                from: Data(contentsOf: path)
            )
        } catch {
            throw Self.backupError(
                code: 422,
                "The staged restore intent is unreadable. Its bytes were preserved and NativeAgent refused to start."
            )
        }
    }

    static func writeRestoreIntent(
        _ intent: NativeBackupRestoreIntent,
        to path: URL
    ) throws {
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(intent), to: path)
    }

    private typealias ScopeStep = (scope: String, removals: [URL], copies: [(from: URL, to: URL)])

    private static func planScopeReplacement(
        _ snapshot: NativeValidatedBackupSnapshot,
        scopes: [String],
        destinationRoot: URL
    ) throws -> [ScopeStep] {
        let fm = FileManager.default
        return try scopes.map { rel -> ScopeStep in
            let source = snapshot.dataDirectory.appendingNativeRelativePath(rel)
            let destination = Self.backupDestination(rel, dataRoot: destinationRoot, personaRoot: snapshot.personaRoot)
            let kept = try Self.unbackedChildren(of: rel, at: destination)
            guard !kept.isEmpty else {
                let present = try Self.pathEntryExists(destination)
                return (scope: rel, removals: present ? [destination] : [], copies: [(from: source, to: destination)])
            }
            let removals = try fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
                .filter { !kept.contains($0.lastPathComponent) }
            let copies = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
                .filter { !$0.lastPathComponent.hasSuffix(".lock") }
                .map { (from: $0, to: destination.appendingPathComponent($0.lastPathComponent)) }
            return (scope: rel, removals: removals, copies: copies)
        }
    }

    private static func applyBackupSnapshot(
        _ snapshot: NativeValidatedBackupSnapshot,
        plan: [ScopeStep],
        destinationRoot: URL,
        checkpoint: RestoreCheckpoint
    ) throws {
        let fm = FileManager.default
        for step in plan {
            try checkpoint.begin(step.scope)
            for removal in step.removals { try fm.removeItem(at: removal) }
            try fm.createDirectory(
                at: Self.backupDestination(step.scope, dataRoot: destinationRoot, personaRoot: snapshot.personaRoot).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            for copy in step.copies {
                try fm.copyItem(at: copy.from, to: copy.to)
                if try copy.to.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    for item in try Self.backupEntries(in: copy.to) where item.lastPathComponent.hasSuffix(".lock") {
                        if try item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                            try fm.removeItem(at: item)
                        }
                    }
                }
            }
            for link in snapshot.links where NativeAgentWorkspaceRoot.relativePath(link.path, under: step.scope) != nil {
                let path = destinationRoot.appendingNativeRelativePath(link.path)
                try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: path.path, withDestinationPath: link.target)
            }
        }
    }

    private static func applyBackupSnapshotPreservingEffectFences(
        target: NativeValidatedBackupSnapshot,
        intent: NativeBackupRestoreIntent,
        checkpoint: RestoreCheckpoint,
        destinationRoot: URL,
        notes: inout [String]
    ) async throws -> (restored: [String], notKept: [String]) {
        guard let id = intent.safetyBackupID else {
            throw Self.backupError(code: 422,
                "The pre-restore backup is missing. Tell the user: NativeAgent cannot replace current data until its backup is kept.")
        }
        let kept = try Self.validateBackupSnapshot(id: id, dataRoot: destinationRoot, requireRestorableAuthority: false,
                                                   personaRoot: target.personaRoot)
        guard kept.manifestSHA256 == intent.safetyManifestSHA256,
              kept.reason == "before restore of \(target.id)" else {
            throw Self.backupError(code: 422,
                "The pre-restore backup changed. Tell the user: NativeAgent kept the restore intent and refused to replace current data.")
        }
        let rechecked = try Self.validateBackupSnapshot(id: target.id, dataRoot: destinationRoot, personaRoot: target.personaRoot)
        guard rechecked.manifestSHA256 == target.manifestSHA256 else {
            throw Self.backupError(code: 422, "The restore backup changed after approval.")
        }
        let generationFloor = max(
            try Self.requiredTranscriptGenerationFloor(in: kept.dataDirectory, epochRoot: destinationRoot),
            try Self.requiredTranscriptGenerationFloor(in: target.dataDirectory, epochRoot: destinationRoot)
        )
        var scopes = target.copied
        var overlays: [() throws -> Void] = []
        func preserve(retaining retainedScope: String? = nil, _ prepare: () throws -> [(path: URL, bytes: Data)]) throws {
            if let retainedScope, !scopes.contains(retainedScope) { return }
            do {
                let writes = try prepare()
                overlays.append {
                    for write in writes { try DurableFiles.writeDataAtomicDurable(write.bytes, to: write.path) }
                }
            } catch {
                guard let retainedScope else { throw error }
                let reason = "\(retainedScope): restore refused because safety evidence could not be merged. \(error.localizedDescription)"
                if intent.mayHaveBegun(retainedScope), try !Self.liveScopeMatches(retainedScope, kept, dataRoot: destinationRoot) {
                    throw Self.backupError(code: 422, """
                        \(reason) Its replacement may have begun and it no longer matches the safety backup, so the current scope cannot be kept.
                        """)
                }
                notes.append(reason)
                scopes.removeAll { $0 == retainedScope }
            }
        }
        try preserve(retaining: ApprovalInbox.restoreScope) {
            try ApprovalInbox.mergeRestoreFences(
                safetyRoot: kept.dataDirectory, targetRoot: target.dataDirectory, destinationRoot: destinationRoot
            ) { path, snapshotRoot in
                try Self.readSealedRestoreFile(path, in: snapshotRoot == kept.dataDirectory ? kept : target)
            }
        }
        func readClock(in snapshot: NativeValidatedBackupSnapshot) throws -> [String: OneClock.Time] {
            let path = OneClock.savedTimesURL(dataRoot: snapshot.dataDirectory)
            return try OneClock.decodeSavedTimes(Self.readSealedRestoreFile(path, in: snapshot))
        }
        let currentClock = try readClock(in: kept)
        let clockPath = OneClock.savedTimesURL(dataRoot: destinationRoot)
        let originalClock = try scopes.contains("clock") ? readClock(in: rechecked) : OneClock.readSavedTimes(at: clockPath)
        try preserve {
            guard let clockWrite = try ClockRestoreFence.prepare(current: currentClock, original: originalClock) else { return [] }
            return [(clockPath, clockWrite)]
        }
        try preserve {
            let path = MemoryStorage.databaseRelativePath
            guard scopes.contains(where: { NativeAgentWorkspaceRoot.relativePath(path, under: $0) != nil }) else { return [] }
            let bytes = try MemoryStorage.prepareRestoreEvidence(
                safety: { try Self.readSealedRestoreFile(kept.dataDirectory.appendingNativeRelativePath($0), in: kept) },
                target: { try Self.readSealedRestoreFile(rechecked.dataDirectory.appendingNativeRelativePath($0), in: rechecked) })
            guard let bytes else { return [] }
            return [(destinationRoot.appendingNativeRelativePath(path), bytes)]
        }
        overlays.append {
            try DataRootLife.begin(in: destinationRoot, id: intent.transactionID)
            try Self.rollTranscriptGenerationsForward(in: destinationRoot, priorGenerationFloor: generationFloor)
        }
        let deskPaths = DeskStore.journalBackupRelativePaths
        let deskScopes = scopes.filter(deskPaths.contains)
        let otherScopes = scopes.filter { !deskPaths.contains($0) }
        let plan = try Self.planScopeReplacement(target, scopes: otherScopes, destinationRoot: destinationRoot)
        let deskFiles = try Self.sealedDeskFiles(target, scopes: deskScopes, destinationRoot: destinationRoot)
        try Self.applyBackupSnapshot(target, plan: plan, destinationRoot: destinationRoot, checkpoint: checkpoint)
        try Self.verifyAppliedSnapshot(target, scopes: otherScopes, destinationRoot: destinationRoot)
        try await Self.applyDeskSnapshot(target, files: deskFiles, scopes: deskScopes, destinationRoot: destinationRoot, checkpoint: checkpoint)
        var notKept: [String] = []
        if let cause = try TelegramConfig.preserveCredential(safetyRoot: kept.dataDirectory, destinationRoot: destinationRoot) {
            notes.append("telegram/config.json: \(cause); current credential grant was not kept.")
            notKept.append("telegram")
        }
        for overlay in overlays { try overlay() }
        return (scopes, notKept)
    }

    private static func sealedDeskFiles(
        _ snapshot: NativeValidatedBackupSnapshot, scopes: [String], destinationRoot: URL
    ) throws -> [(scope: String, path: URL, bytes: Data)] {
        try scopes.map { relative in
            let source = snapshot.dataDirectory.appendingNativeRelativePath(relative)
            guard let bytes = try Self.readSealedRestoreFile(source, in: snapshot) else {
                throw Self.backupError(code: 422, "The sealed Desk backup is missing \(relative).")
            }
            return (scope: relative, path: Self.backupDestination(relative, dataRoot: destinationRoot), bytes: bytes)
        }
    }

    private static func applyDeskSnapshot(
        _ snapshot: NativeValidatedBackupSnapshot, files: [(scope: String, path: URL, bytes: Data)], scopes: [String],
        destinationRoot: URL, checkpoint: RestoreCheckpoint
    ) async throws {
        guard !scopes.isEmpty else { return }
        let desk = DeskStore(dataRoot: destinationRoot)
        try await desk.withJournalLock {
            for file in files {
                try checkpoint.begin(file.scope)
                try DurableFiles.writeDataAtomicDurable(file.bytes, to: file.path)
            }
            for relative in DeskStore.journalBackupRelativePaths where !scopes.contains(relative) {
                let path = Self.backupDestination(relative, dataRoot: destinationRoot)
                guard try Self.pathEntryExists(path) else { continue }
                try checkpoint.begin(relative)
                if unlink(path.path) != 0, errno != ENOENT {
                    throw Self.backupError(code: 500, "Could not remove Desk file absent from the sealed backup: \(relative).")
                }
            }
            try DurableFiles.syncDirectory(desk.opsPath.deletingLastPathComponent())
            try Self.verifyAppliedSnapshot(snapshot, scopes: scopes, destinationRoot: destinationRoot)
        }
    }

    static func requiredTranscriptGenerationFloor(in root: URL, epochRoot: URL? = nil) throws -> Int64 {
        let archive = root.appendingPathComponent("chat/archive/sessions.jsonl")
        var floor: Int64 = 0
        for index in [DataRootPaths.chatSessionIndex(in: root), archive] {
            do {
                try Self.requireRegularFile(index, maximumBytes: nil)
            } catch CocoaError.fileReadNoSuchFile where index == archive {
                continue
            }
            let rows = index == archive
                ? try ChatSessionRetention.archiveIndexRows(dataRoot: root)
                : try ChatSessionIndexFile.loadObjectRowsForMutation(at: index)
            try Self.requireRegularFile(index, maximumBytes: nil)
            for row in rows {
                guard case .string(let id)? = row["id"], !id.isEmpty,
                      case .int(let value)? = row[ChatSessionIndexFile.transcriptGenerationKey],
                      value >= 0, value <= Int64.max - 2 else {
                    throw Self.backupError(code: 422, "A session's transcript generation is missing, malformed or exhausted: \(index.path)")
                }
                floor = max(floor, value)
            }
        }
        let epochPath = Self.transcriptRestoreEpochPath(in: epochRoot ?? root)
        do {
            try Self.requireRegularFile(epochPath, maximumBytes: 1024)
        } catch CocoaError.fileReadNoSuchFile {
            return floor
        }
        guard case .object(let object) = try JSONValue.parse(Data(contentsOf: epochPath)),
              case .int(let value)? = object["epoch"], value >= 0, value <= Int64.max - 2 else {
            throw Self.backupError(code: 422, "The transcript restore epoch is malformed or exhausted: \(epochPath.path)")
        }
        return max(floor, value)
    }

    private static func rollTranscriptGenerationsForward(
        in root: URL,
        priorGenerationFloor: Int64
    ) throws {
        let path = DataRootPaths.chatSessionIndex(in: root)
        let restoredFloor = try Self.requiredTranscriptGenerationFloor(in: root)
        var rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: path)
        guard !rows.isEmpty else { return }
        let epoch = try Self.bumpTranscriptRestoreEpoch(in: root, atLeast: max(priorGenerationFloor, restoredFloor))
        for index in rows.indices {
            rows[index][ChatSessionIndexFile.transcriptGenerationKey] = .int(epoch + 1)
        }
        do {
            try ChatSessionIndexFile.write(rows, to: path)
        } catch {
            throw Self.backupError(
                code: 500,
                "The restored session index could not be re-stamped with newer transcript versions: \(error.localizedDescription)"
            )
        }
    }

    private static func transcriptRestoreEpochPath(in root: URL) -> URL {
        root
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("transcript_restore_epoch.json")
    }

    private static func bumpTranscriptRestoreEpoch(
        in root: URL,
        atLeast floor: Int64
    ) throws -> Int64 {
        let path = Self.transcriptRestoreEpochPath(in: root)
        guard floor <= Int64.max - 2 else {
            throw Self.backupError(code: 422, "Transcript versions are exhausted.")
        }
        let next = floor + 1
        do {
            try DurableFiles.writeDataAtomicDurable(
                JSONValue.object(["epoch": .int(next)]).serializedData(pretty: false), to: path)
        } catch {
            throw Self.backupError(
                code: 500,
                """
                    The transcript restore epoch could not be recorded, so the restored transcripts could not be raised above what the phone already \
                    holds: \(error.localizedDescription)
                    """
            )
        }
        return next
    }

    private static func verifyAppliedSnapshot(
        _ snapshot: NativeValidatedBackupSnapshot,
        scopes: [String],
        destinationRoot: URL
    ) throws {
        func isRestored(_ path: String) -> Bool {
            scopes.contains { NativeAgentWorkspaceRoot.relativePath(path, under: $0) != nil }
        }
        for file in snapshot.files where isRestored(file.path) {
            let destination = Self.backupDestination(file.path, dataRoot: destinationRoot, personaRoot: snapshot.personaRoot)
            try Self.requireRegularFile(destination, maximumBytes: nil)
            let measured = try Self.fileDigest(destination)
            guard measured.sizeBytes == file.sizeBytes,
                  measured.sha256 == file.sha256 else {
                throw Self.backupError(code: 500, "Restored file failed SHA-256 verification: \(file.path)")
            }
        }
        for link in snapshot.links where isRestored(link.path) {
            let path = destinationRoot.appendingNativeRelativePath(link.path)
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: path.path)
            guard target == link.target else {
                throw Self.backupError(code: 500, "Restored link failed verification: \(link.path)")
            }
        }
    }

    private static func readSealedRestoreFile(_ path: URL, in snapshot: NativeValidatedBackupSnapshot) throws -> Data? {
        let directory = path.deletingLastPathComponent()
        guard let relative = NativeAgentWorkspaceRoot.relativePath(directory.path, under: snapshot.dataDirectory.path), !relative.isEmpty else {
            throw Self.backupError(code: 422, "Restore evidence is outside the sealed backup.")
        }
        let requested = "\(relative)/\(path.lastPathComponent)"
        guard !snapshot.links.contains(where: { $0.path.lowercased() == requested.lowercased() }) else {
            throw Self.backupError(code: 422, "Restore evidence is a symbolic link: \(requested)")
        }
        do {
            try Self.requireRegularDirectory(directory.deletingLastPathComponent())
            try Self.requireRegularDirectory(directory)
            try Self.requireRegularFile(path, maximumBytes: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            guard !snapshot.files.contains(where: { $0.path.lowercased() == requested.lowercased() }) else { throw error }
            return nil
        }
        let data = try Data(contentsOf: path, options: .mappedIfSafe)
        guard let name = try path.resourceValues(forKeys: [.nameKey]).name,
              let file = snapshot.files.first(where: { $0.path == "\(relative)/\(name)" }),
              file.sizeBytes == Int64(data.count), file.sha256 == SHA256Hex.of(data) else {
            throw Self.backupError(code: 422, "Restore evidence does not match the sealed backup: \(path.lastPathComponent)")
        }
        return data
    }

    private static func unbackedChildren(of rel: String, at destination: URL) throws -> Set<String> {
        guard rel == "senses" else { return [] }
        do { try Self.requireRegularDirectory(destination) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        let children = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        return Set(children.map(\.lastPathComponent)).intersection(Self.unbackedSenseNames)
    }
}
