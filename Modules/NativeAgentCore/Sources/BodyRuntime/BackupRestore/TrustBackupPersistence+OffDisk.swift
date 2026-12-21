import Darwin
import Foundation
import GRDB
import SQLite3
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
import SenseCore
import NativeAgentCore
import Synchronization
// Blueprint: | `TrustBackupPersistence+OffDisk.swift` | Credential-filtered snapshots, checked archive publication and retention, and read-only recognition of existing folder backups |

public struct OffDiskCopyReading: Sendable {
    public let newest: (url: URL, capturedAt: Date, identity: String?)?
    public let unreadable: [String]

    public var words: String {
        var text = newest.map {
            "newest verified off-disk copy \($0.url.lastPathComponent), captured \(ISO8601DateFormatter().string(from: $0.capturedAt))"
        } ?? "no verified off-disk copy yet"
        if !unreadable.isEmpty {
            text += "; unreadable now, kept and not counted: " + unreadable.prefix(3).joined(separator: ", ")
                + (unreadable.count > 3 ? " and \(unreadable.count - 3) more" : "")
        }
        return text
    }
}

struct OffDiskRetentionFailure: LocalizedError {
    let copy: String
    let capturedAt: String
    let cause: String
    var errorDescription: String? {
        "off-disk copy \(copy) was captured at \(capturedAt) and verified; removing older copies failed: \(cause)"
    }
}

extension TrustBackupPersistence {
    private static let offDiskBackupKeepCount = 14
    private static let offDiskCompletionRecord = "completion.json"
    static let offDiskManifestByteLimit = 64 * 1024 * 1024
    private static let offDiskExperienceRecord = "experiences/experiences.sqlite"
    private static let offDiskOwedExperienceWrites = "experiences/owed_writes.jsonl"
    private static let offDiskCognitionRecord = "cognition/cognition.sqlite"

    private static func offDiskBackupFolderFormatter(archived: Bool = false) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = archived ? "yyyy-MM-dd-HHmmss-SSS" : "yyyy-MM-dd-HHmmss"
        return formatter
    }

    public static func offDiskBackupParent() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            .appendingPathComponent("NativeAgent-Backups", isDirectory: true)
    }

    private struct OffDiskFolder {
        let url: URL
        let date: Date
        let archived: Bool
    }

    public static func offDiskCopies(in parent: URL) throws -> OffDiskCopyReading {
        var unreadable: [String] = []
        for folder in try Self.offDiskFolders(in: parent) {
            do {
                if folder.archived {
                    if let record = try Self.archiveEvidence(folder) {
                        return OffDiskCopyReading(newest: (folder.url, folder.date, record.identitySHA256), unreadable: unreadable)
                    }
                } else if try Self.legacyEvidence(folder) {
                    return OffDiskCopyReading(newest: (folder.url, folder.date, nil), unreadable: unreadable)
                }
                unreadable.append("\(folder.url.lastPathComponent) (invalid evidence)")
            } catch {
                unreadable.append("\(folder.url.lastPathComponent) (\(error.localizedDescription))")
            }
        }
        return OffDiskCopyReading(newest: nil, unreadable: unreadable)
    }

    private struct CheckedArchive: Sendable {
        let generation: PhysiologySelfWriteRegistry.FileGeneration
        let record: OffDiskArchive
    }

    private static let checkedArchives = Mutex<[String: CheckedArchive]>([:])
    private static let verifiedLegacy = Mutex<[String: Date]>([:])

    static func lastVerifiedOffDisk(in parent: URL) -> (url: URL, capturedAt: Date, identity: String?)? {
        let archives = checkedArchives.withLock { $0 }
        let folders = verifiedLegacy.withLock { $0 }
        let candidates = archives.compactMap { path, item -> (URL, Date, String?)? in
            let folder = URL(fileURLWithPath: path, isDirectory: false).deletingLastPathComponent()
            guard folder.deletingLastPathComponent().path == parent.path,
                  let at = NativeTimestampFormat.parseISO8601FractionalFirst(item.record.capturedAt) else { return nil }
            return (folder, at, item.record.identitySHA256)
        }
        var latest = candidates.max { $0.1 < $1.1 }
        for (path, at) in folders where at > (latest?.1 ?? .distantPast) {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            if folder.deletingLastPathComponent().path == parent.path { latest = (folder, at, nil) }
        }
        return latest
    }

    static func cloudStatus(of folder: URL, archived: Bool) -> String {
        do {
            try requireRegularDirectory(folder)
            let urls = archived ? [folder, folder.appendingPathComponent(OffDiskArchive.filename),
                                   folder.appendingPathComponent(offDiskCompletionRecord)] : [folder]
            let flags = try urls.map { url in
                try url.resourceValues(forKeys: [.isHiddenKey, .ubiquitousItemIsUploadingKey,
                    .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
            }
            let visibility = flags.contains { $0.isHidden == true } ? ", hidden in Finder" : ""
            let scope = archived ? "iCloud" : "iCloud folder only"
            if flags.contains(where: { $0.ubiquitousItemUploadingError != nil }) { return scope + " upload error" + visibility }
            if flags.contains(where: { $0.ubiquitousItemIsUploading == true }) { return scope + " uploading" + visibility }
            if flags.allSatisfy({ $0.ubiquitousItemIsUploaded == true }) { return scope + " uploaded" + visibility }
            return scope + " upload unconfirmed" + visibility
        } catch {
            return "iCloud status unavailable"
        }
    }

    private static func archiveReceipt(_ folder: OffDiskFolder) throws -> OffDiskArchive? {
        guard let bytes = try Self.offDiskEvidenceBytes(folder.url.appendingPathComponent(Self.offDiskCompletionRecord), limit: 4_096),
              let record = try? JSONDecoder().decode(OffDiskArchive.self, from: bytes),
              UUID(uuidString: record.snapshot) != nil,
              let date = NativeTimestampFormat.parseISO8601FractionalFirst(record.capturedAt),
              abs(date.timeIntervalSince(folder.date)) < 0.0005,
              Self.isValidSHA256(record.manifestSHA256), Self.isValidSHA256(record.identitySHA256),
              Self.isValidSHA256(record.archiveSHA256), record.sizeBytes > 0,
              let info = try VerifiedPath.entryMetadata(folder.url.appendingPathComponent(OffDiskArchive.filename)),
              info.st_mode & S_IFMT == S_IFREG, info.st_size == record.sizeBytes else { return nil }
        return record
    }

    private static func archiveEvidence(_ folder: OffDiskFolder) throws -> OffDiskArchive? {
        let url = folder.url.appendingPathComponent(OffDiskArchive.filename)
        guard let record = try Self.archiveReceipt(folder),
              let checked = try Self.checkedArchive(url, record: record) else { return nil }
        checkedArchives.withLock { $0[url.path] = checked }
        return record
    }

    private static func checkedArchive(_ url: URL, record: OffDiskArchive) throws -> CheckedArchive? {
        guard let info = try VerifiedPath.entryMetadata(url), info.st_mode & S_IFMT == S_IFREG,
              info.st_size == record.sizeBytes else { return nil }
        try VolumeIO.requireReadyForReading(url)
        let generation = PhysiologySelfWriteRegistry.FileGeneration.from(info)
        if let known = checkedArchives.withLock({ $0[url.path] }), known.generation == generation, known.record == record {
            return known
        }
        let handle = try DurableFiles.openRegularFeed(url)
        defer { try? handle.close() }
        func sameFile(_ other: stat) -> Bool {
            other.st_mode & S_IFMT == S_IFREG && info.st_dev == other.st_dev
                && info.st_ino == other.st_ino && info.st_gen == other.st_gen && info.st_size == other.st_size
                && info.st_mtimespec.tv_sec == other.st_mtimespec.tv_sec
                && info.st_mtimespec.tv_nsec == other.st_mtimespec.tv_nsec
        }
        var opened = stat()
        guard unsafe fstat(handle.fileDescriptor, &opened) == 0, sameFile(opened) else {
            throw backupError(code: 409, "The off-disk archive changed as it opened.")
        }
        guard try fileDigest(handle) == (record.sizeBytes, record.archiveSHA256) else { return nil }
        guard let after = try VerifiedPath.entryMetadata(url), sameFile(after) else {
            throw backupError(code: 409, "The off-disk archive changed while checking its bytes.")
        }
        return CheckedArchive(generation: PhysiologySelfWriteRegistry.FileGeneration.from(after), record: record)
    }

    private static func legacyEvidence(_ entry: OffDiskFolder) throws -> Bool {
        let folder = entry.url
        if verifiedLegacy.withLock({ $0[folder.path] != nil }) { return true }
        guard let recordData = try Self.offDiskEvidenceBytes(folder.appendingPathComponent(Self.offDiskCompletionRecord), limit: 4_096),
              case .object(let record)? = try? JSONValue.parse(recordData),
              case .string(let snapshot)? = record["snapshot"],
              case .string(let digest)? = record["manifestSHA256"],
              case .string(let capturedAt)? = record["capturedAt"],
              ISO8601DateFormatter().date(from: capturedAt) == entry.date,
              let manifestData = try Self.offDiskEvidenceBytes(folder.appendingPathComponent("manifest.json"),
                                                               limit: Self.offDiskManifestByteLimit),
              SHA256Hex.of(manifestData) == digest,
              case .object(let manifest)? = try? JSONValue.parse(manifestData),
              manifest["kind"] == .string("offdisk_backup"), manifest["id"] == .string(snapshot),
              manifest["createdAt"] == .string(capturedAt),
              case .array(let listed)? = manifest["files"] else { return false }
        var expected: [String: Int64] = [:]
        for value in listed {
            guard case .object(let file) = value, case .string(let path)? = file["path"],
                  case .int(let size)? = file["sizeBytes"] else { return false }
            expected[path] = size
        }
        let dataDir = folder.appendingPathComponent("data", isDirectory: true)
        guard try Self.offDiskEntryMode(dataDir) == S_IFDIR else { return false }
        let root = dataDir.standardizedFileURL.path
        var found: [String: Int64] = [:]
        for item in try Self.backupEntries(in: dataDir) where !item.lastPathComponent.hasSuffix(".lock") {
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isDirectory == true, values.isSymbolicLink != true { continue }
            guard let relative = NativeAgentWorkspaceRoot.relativePath(item.standardizedFileURL.path, under: root) else { return false }
            if item.lastPathComponent == ".DS_Store", expected[relative] == nil { continue }
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { return false }
            found[relative] = Int64(size)
        }
        guard found == expected else { return false }
        verifiedLegacy.withLock { $0[folder.path] = entry.date }
        return true
    }

    private static func offDiskEntryMode(_ url: URL) throws -> mode_t? {
        var info = stat()
        guard unsafe lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return info.st_mode & S_IFMT
    }

    private static func offDiskEvidenceBytes(_ url: URL, limit: Int) throws -> Data? {
        var info = stat()
        guard unsafe lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        guard info.st_size <= Int64(limit) else {
            throw Self.backupError(code: 413, "\(url.lastPathComponent) is \(info.st_size) bytes, over the \(limit)-byte off-disk evidence limit.")
        }
        return try VolumeIO.contents(of: url, options: [.mappedIfSafe])
    }

    private static func offDiskFolders(in parent: URL) throws -> [OffDiskFolder] {
        guard try Self.pathEntryExists(parent) else { return [] }
        try Self.requireRegularDirectory(parent)
        let legacy = Self.offDiskBackupFolderFormatter()
        let archive = Self.offDiskBackupFolderFormatter(archived: true)
        return try FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []
        ).compactMap { url -> OffDiskFolder? in
            let name = url.lastPathComponent
            let archived = name.count == "auto-yyyy-MM-dd-HHmmss-SSS".count
            let formatter = archived ? archive : legacy
            let stamp = String(name.dropFirst("auto-".count))
            guard name.hasPrefix("auto-"), let date = formatter.date(from: stamp), formatter.string(from: date) == stamp,
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { return nil }
            return OffDiskFolder(url: url, date: date, archived: archived)
        }.sorted { $0.date > $1.date }
    }

    public static func createOffDiskBackup(
        reason: String,
        dataRoot root: URL,
        parent: URL,
        now: Date = Date()
    ) async throws -> URL {
        let fm = FileManager.default
        let capturedAt = NativeTimestampFormat.fractionalZulu(now)
        guard let capture = NativeTimestampFormat.parseISO8601FractionalFirst(capturedAt) else {
            throw Self.backupError(code: 500, "Invalid backup time.")
        }
        let name = "auto-" + Self.offDiskBackupFolderFormatter(archived: true).string(from: capture)
        let destination = parent.appendingPathComponent(name, isDirectory: true)
        let snapshot = UUID().uuidString.lowercased()
        let work = fm.temporaryDirectory.appendingPathComponent("NativeAgent-offdisk-\(snapshot)", isDirectory: true)
        let staging = work.appendingPathComponent("stage", isDirectory: true)
        let publication = work.appendingPathComponent(name, isDirectory: true)
        let archive = publication.appendingPathComponent(OffDiskArchive.filename)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var publishing = false
        defer { if !publishing { try? fm.removeItem(at: work) } }
        let files = try await Self.writeBackupSnapshot(
            id: snapshot, reason: reason, createdAt: capturedAt, dataRoot: root, into: staging, offDisk: true
        ).files
        try Task.checkCancellation()
        try fm.createDirectory(at: publication, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let record = try Self.packOffDiskArchive(from: staging, to: archive, files: files, snapshot: snapshot, capturedAt: capturedAt)
        try Task.checkCancellation()
        publishing = true
        let retentionFailure = try await settle { () async throws -> String? in
            try await VolumeIO.run(on: .archives, onFinish: {
                do { try FileManager.default.removeItem(at: work) }
                catch { NSLog("[OffDiskBackup] staging cleanup unavailable: %@", error.localizedDescription) }
            }) {
                let fm = FileManager.default
                try Self.requireRegularDirectory(parent.deletingLastPathComponent())
                if try !Self.pathEntryExists(parent) {
                    try fm.createDirectory(at: parent, withIntermediateDirectories: false)
                }
                try Self.requireRegularDirectory(parent)
                guard let checked = try Self.checkedArchive(archive, record: record) else {
                    throw Self.backupError(code: 500, "The off-disk archive does not match the bytes that were checked.")
                }
                let completion = publication.appendingPathComponent(Self.offDiskCompletionRecord)
                try Self.writeCodableJSON(record, to: completion)
                guard let bytes = try Self.offDiskEvidenceBytes(completion, limit: 4_096),
                      try JSONDecoder().decode(OffDiskArchive.self, from: bytes) == record else {
                    throw Self.backupError(code: 500, "The off-disk completion record could not be verified.")
                }
                try fm.moveItem(at: publication, to: destination)
                checkedArchives.withLock { $0[destination.appendingPathComponent(OffDiskArchive.filename).path] = checked }
            }
            do {
                try await VolumeIO.run(on: .archives) { try Self.retainOffDiskCopies(in: parent, committed: destination) }
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        if let retentionFailure {
            throw OffDiskRetentionFailure(copy: destination.lastPathComponent, capturedAt: capturedAt, cause: retentionFailure)
        }
        return destination
    }

    private static func retainOffDiskCopies(in parent: URL, committed: URL) throws {
        let intact = try Self.offDiskFolders(in: parent).filter { $0.archived && (try? Self.archiveReceipt($0)) != nil }
        guard intact.count > offDiskBackupKeepCount,
              intact.first?.url.standardizedFileURL == committed.standardizedFileURL else { return }
        let surplus = intact.dropFirst(offDiskBackupKeepCount).reversed().map(\.url)
        guard let oldest = try surplus.first(where: { folder in
            let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            return Set(contents).subtracting([".DS_Store"]) == [OffDiskArchive.filename, offDiskCompletionRecord]
        }) else {
            throw backupError(code: 409, "Older copies hold files NativeAgent did not write: "
                + surplus.prefix(3).map(\.lastPathComponent).joined(separator: ", "))
        }
        try FileManager.default.removeItem(at: oldest)
        checkedArchives.withLock { $0[oldest.appendingPathComponent(OffDiskArchive.filename).path] = nil }
    }

    static func convertSQLiteCopiesToRollbackJournal(in dataDir: URL) throws {
        var databases: [URL] = []
        for item in try Self.backupEntries(in: dataDir)
        where try item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            if try Self.sqliteIsWALMode(item) != nil { databases.append(item) }
        }
        for database in databases {
            var db: OpaquePointer?
            defer { unsafe sqlite3_close_v2(db) }
            guard unsafe sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
                throw Self.backupError(code: 500, "SQLite copy could not be opened: \(database.lastPathComponent)")
            }
            var statement: OpaquePointer?
            defer { unsafe sqlite3_finalize(statement) }
            guard unsafe sqlite3_prepare_v2(db, "PRAGMA journal_mode=DELETE", -1, &statement, nil) == SQLITE_OK,
                  unsafe sqlite3_step(statement) == SQLITE_ROW,
                  let mode = unsafe sqlite3_column_text(statement, 0),
                  unsafe String(cString: mode).lowercased() == "delete" else {
                throw Self.backupError(code: 500, "SQLite copy could not leave WAL mode: \(database.lastPathComponent)")
            }
            var check: OpaquePointer?
            defer { unsafe sqlite3_finalize(check) }
            guard unsafe sqlite3_prepare_v2(db, "PRAGMA quick_check", -1, &check, nil) == SQLITE_OK,
                  unsafe sqlite3_step(check) == SQLITE_ROW,
                  let result = unsafe sqlite3_column_text(check, 0),
                  unsafe String(cString: result) == "ok" else {
                throw Self.backupError(code: 500, "SQLite copy failed quick_check: \(database.lastPathComponent)")
            }
        }
        for database in databases {
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: database.path + suffix)
                if try Self.pathEntryExists(sidecar) {
                    try FileManager.default.removeItem(at: sidecar)
                }
            }
        }
    }

    private static func sqliteIsWALMode(_ url: URL) throws -> Bool? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 20) ?? Data()
        guard header.count == 20, header.prefix(16) == Data("SQLite format 3\u{0}".utf8) else { return nil }
        return header[18] == 2
    }

    private static let offDiskExcludedPaths: Set<String> = [
        "extras", "backups", "production", "chat/index", "activity_watch",
        "logs", "diagnostics", "crash_reports", "ui-frames", "mobile_snapshot_cache",
        "traces", "turn_traces", "body", "builder_audit", "memory/backups",
        "cognition/caring_appraisals.jsonl", "context/feedback.jsonl", "mac_control_audit.jsonl",
        "slack/receipts.jsonl", "scheduler/retired.jsonl", "mobile_push/apns_outcomes.jsonl", "doctor/repair_receipts.jsonl",
        "senses/ledger",
        "senses/news",
        "ability_fetches", "tool_results",
    ]

    private static let offDiskProviderFiles: Set<String> = ["providers/active.json", "providers/surfaces.json"]

    private static let outgoingCredentialStores: Set<String> = [
        "security", "secrets", "oauth_tokens", "oauth_apps", "claude-bridge", "nextgen/remote",
    ]

    static func isOutgoingCredential(_ relative: String, _ url: URL) -> Bool {
        isCredentialFile(url)
            || outgoingCredentialStores.contains { NativeAgentWorkspaceRoot.relativePath(relative, under: $0) != nil }
            || (NativeAgentWorkspaceRoot.relativePath(relative, under: "providers").map({ !$0.isEmpty }) == true && !offDiskProviderFiles.contains(relative))
    }

    private static func isOffDiskExcluded(_ relative: String, _ url: URL) -> Bool {
        relative.hasSuffix(".lock")
            || Self.isOutgoingCredential(relative, url)
            || Self.offDiskExcludedPaths.contains { NativeAgentWorkspaceRoot.relativePath(relative, under: $0) != nil }
    }

    private enum OffDiskEntry: Sendable { case absent, regular, other }

    private struct AttentionHold: Sendable {
        var experiences: DatabaseSnapshot?
        var owed: Data?
        var cognition: DatabaseSnapshot?
        var held: Set<String> = []
    }

    static func copyOffDiskAttentionStores(_ sources: [URL], into dataDir: URL, dataRoot root: URL) async throws -> [String] {
        let store = ExperienceStore.at(root)
        let folders = Set(sources.map(\.lastPathComponent))
        var hold = try await store.withWritesHeld { () throws -> AttentionHold in
            var taken = AttentionHold()
            if folders.contains("experiences") {
                switch try Self.offDiskEntry(Self.offDiskExperienceRecord, in: root) {
                case .absent: taken.held.insert(Self.offDiskExperienceRecord)
                case .regular:
                    taken.experiences = try store.offDiskSnapshot()
                    taken.held.insert(Self.offDiskExperienceRecord)
                case .other: break
                }
                let owed = try Self.offDiskOwedWrites(in: root)
                taken.owed = owed.bytes
                if owed.entry != .other { taken.held.insert(Self.offDiskOwedExperienceWrites) }
            }
            if folders.contains("cognition") {
                switch try Self.offDiskEntry(Self.offDiskCognitionRecord, in: root) {
                case .absent: taken.held.insert(Self.offDiskCognitionRecord)
                case .regular:
                    var configuration = Configuration()
                    configuration.readonly = true
                    configuration.busyMode = .immediateError
                    configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA busy_timeout = 0") }
                    let record = root.appendingNativeRelativePath(Self.offDiskCognitionRecord)
                    taken.cognition = try DatabasePool(path: record.path, configuration: configuration).makeSnapshot()
                    taken.held.insert(Self.offDiskCognitionRecord)
                case .other: break
                }
            }
            return taken
        }
        if let cognition = hold.cognition {
            let queue = try DatabaseQueue(path: try Self.privateOffDiskFile(Self.offDiskCognitionRecord, in: dataDir).path)
            try cognition.backup(to: queue, pagesPerStep: 1_024) { _ in try Task.checkCancellation() }
            try queue.close()
            hold.cognition = nil
        }
        if let experiences = hold.experiences {
            try ExperienceStore.exportOffDiskBackup(
                from: experiences, to: try Self.privateOffDiskFile(Self.offDiskExperienceRecord, in: dataDir))
            hold.experiences = nil
        }
        if let owed = hold.owed {
            let copy = dataDir.appendingNativeRelativePath(Self.offDiskOwedExperienceWrites)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: copy.path, contents: owed, attributes: [.posixPermissions: 0o600]) else {
                throw Self.backupError(code: 500, "The staged copy of owed_writes.jsonl could not be written.")
            }
        }
        var copied: [String] = []
        for source in sources {
            copied += try await Self.copyOffDiskEntry(source, relative: source.lastPathComponent, into: dataDir, dataRoot: root, held: hold.held)
        }
        return copied
    }

    private static func offDiskEntry(_ relative: String, in root: URL) throws -> OffDiskEntry {
        let record = root.appendingNativeRelativePath(relative)
        let folder = record.deletingLastPathComponent()
        guard try Self.pathEntryExists(folder) else { return .absent }
        let directory = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory.isDirectory == true, directory.isSymbolicLink != true else { return .other }
        guard try Self.pathEntryExists(record) else { return .absent }
        let file = try record.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return file.isRegularFile == true && file.isSymbolicLink != true ? .regular : .other
    }

    private static func offDiskOwedWrites(in root: URL) throws -> (entry: OffDiskEntry, bytes: Data?) {
        let entry = try Self.offDiskEntry(Self.offDiskOwedExperienceWrites, in: root)
        guard entry == .regular else { return (entry, nil) }
        let path = root.appendingNativeRelativePath(Self.offDiskOwedExperienceWrites).path
        let fd = unsafe Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT { return (.absent, nil) }
            if code == ELOOP { return (.other, nil) }
            throw Self.backupError(code: 500, "owed_writes.jsonl could not be opened: \(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0 else {
            let code = errno
            throw Self.backupError(code: 500, "owed_writes.jsonl could not be read: \(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)")
        }
        guard info.st_mode & S_IFMT == S_IFREG else { return (.other, nil) }
        return (.regular, try handle.readToEnd() ?? Data())
    }

    private static func privateOffDiskFile(_ relative: String, in dataDir: URL) throws -> URL {
        let file = dataDir.appendingNativeRelativePath(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = unsafe Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let code = errno
            throw Self.backupError(code: 500, "The staged copy of \(relative) could not be created: \(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)")
        }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: true).close()
        return file
    }

    static func copyOffDiskEntry(
        _ source: URL, relative: String, into dataDir: URL, dataRoot root: URL, held: Set<String> = []
    ) async throws -> [String] {
        guard !Self.isOffDiskExcluded(relative, source), !held.contains(relative) else { return [] }
        let name = source.lastPathComponent
        if name.hasSuffix("_base.json"), try Self.pathEntryExists(source.deletingLastPathComponent()
            .appendingPathComponent(String(name.dropLast("_base.json".count)) + ".jsonl")) { return [] }
        guard source.pathExtension == "jsonl" else {
            return try await Self.copyOffDiskItem(source, relative: relative, into: dataDir, dataRoot: root, held: held) ? [relative] : []
        }
        return try await DurableFiles.withFileLock(source) {
            var copied: [String] = []
            if try await Self.copyOffDiskItem(source, relative: relative, into: dataDir, dataRoot: root) {
                copied.append(relative)
            }
            let baseName = source.deletingPathExtension().lastPathComponent + "_base.json"
            let base = source.deletingLastPathComponent().appendingPathComponent(baseName)
            let baseRelative = String(relative.dropLast(name.count)) + baseName
            if try Self.pathEntryExists(base),
               try await Self.copyOffDiskItem(base, relative: baseRelative, into: dataDir, dataRoot: root) {
                copied.append(baseRelative)
            }
            return copied
        }
    }

    static func copyOffDiskItem(
        _ source: URL,
        relative: String,
        into dataDir: URL,
        dataRoot root: URL,
        held: Set<String> = []
    ) async throws -> Bool {
        guard !Self.isOffDiskExcluded(relative, source) else { return false }
        let destination = dataDir.appendingNativeRelativePath(relative)
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            try Self.copyBackupLink(from: source, to: destination)
            return true
        }
        if values.isDirectory == true {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let children = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [])
                .sorted {
                    ($0.lastPathComponent == "sessions.jsonl" ? 0 : 1, $0.lastPathComponent)
                        < ($1.lastPathComponent == "sessions.jsonl" ? 0 : 1, $1.lastPathComponent)
                }
            let names = Set(children.map(\.lastPathComponent))
            for child in children {
                let name = child.lastPathComponent
                if ["-wal", "-shm", "-journal"].contains(where: { suffix in
                    let base = String(name.dropLast(suffix.count))
                    return name.hasSuffix(suffix) && names.contains(base)
                        && (try? Self.sqliteIsWALMode(source.appendingPathComponent(base))).flatMap { $0 } != nil
                }) { continue }
                if name.hasPrefix("."), name.hasSuffix(".tmp") { continue }
                _ = try await Self.copyOffDiskEntry(child, relative: relative + "/" + name, into: dataDir, dataRoot: root, held: held)
            }
            return true
        } else if values.isRegularFile != true {
            throw Self.backupError(code: 422, "Backup source contains a non-regular item: \(relative)")
        }
        if relative == Self.offDiskExperienceRecord || relative == Self.offDiskCognitionRecord {
            throw Self.backupError(code: 409, "\(relative) became a database after the attention stores were held; nothing was copied live.")
        }
        if relative == "memory/memory.sqlite" {
            try Self.copyLiveSQLite(from: source, to: destination)
            return true
        }
        if let walMode = try Self.sqliteIsWALMode(source),
           try !walMode || Self.pathEntryExists(URL(fileURLWithPath: source.path + "-wal")) {
            try Self.copyLiveSQLite(from: source, to: destination)
            return true
        }
        let locked = relative.hasPrefix("memory/") || relative == "chat/sessions.json"
            || relative.hasPrefix("chat/messages/") || relative.hasPrefix("chat/session_state/")
            || relative.hasPrefix("chat/archive/")
        do {
            try await Self.copyLockedSnapshotFile(from: source, to: destination, locking: locked, staged: true)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return false
        }
        return true
    }

    private static func isCredentialFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return ["auth.json", "oauth_app.json", "macctl_bridge.json", "browser_ipc.json"].contains(name)
            || ["token", "secret", "credential", "signing_key"].contains { name.contains($0) }
            || ["p8", "pem", "key", "p12", "pfx"].contains(url.pathExtension.lowercased())
            || ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains { name.hasPrefix($0) }
            || ["/config/config.json", "/telegram/config.json", "/mcp/servers.json", "/agents/peers.json"]
                .contains { url.path.hasSuffix($0) }
    }
}
