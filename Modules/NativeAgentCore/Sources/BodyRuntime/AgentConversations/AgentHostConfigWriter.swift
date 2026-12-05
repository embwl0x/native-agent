import ProviderRouting
import NativeAgentShared
import Darwin
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentHostConfigWriter.swift` | Checked host file edits, staged replacement and owned backup transactions. |

public enum AgentHostConfigWriter {
    public enum Failure: Error, LocalizedError, Equatable {
        case unreadable(String)
        case unparsable(String)
        case tooLarge
        case backupFailed
        case writeFailed
        case receiptFailed(path: String, detail: String)
        case cleanupFailed(path: String, detail: String)
        case removalFailed(path: String, displaced: String, detail: String)
        case publicationUnconfirmed(String)
        case changedUnderneath
        case entryExists(String)
        case staleEntry(at: String, helper: String, gone: Bool)

        public var errorDescription: String? {
            switch self {
            case .staleEntry(let at, let helper, let gone):
                return """
                    The entry at \(at) was not written for this contact (its command is \
                    \(helper)\(gone ? ", which does not exist" : "")). agent.connect replaces it with this app's entry and keeps a backup beside \
                    the file; nothing was changed.
                    """
            case .entryExists(let at):
                return """
                    Connector collision at \(at). The existing entry belongs to another contact or has no peer ID. Review its ownership or change \
                    the recipe's configPath/format; it was left unchanged.
                    """
            case .changedUnderneath:
                return "The settings file changed while I was working; nothing was written."
            case .unreadable(let detail): return "The configuration file could not be read safely: \(detail)."
            case .unparsable(let detail): return "The configuration file could not be parsed: \(detail). Existing bytes were preserved and nothing was changed."
            case .tooLarge: return "The configuration file exceeds the bounded size this writer will edit. Nothing was changed."
            case .backupFailed: return "A timestamped backup could not be written beside the configuration file, so the file was left untouched."
            case .writeFailed: return "The configuration replacement failed. Inspect the configuration and its recorded backup before another change."
            case .receiptFailed(let path, let detail): return """
                The configuration was saved, but its ownership receipt or backup cleanup failed at \(path): \(detail). Inspect the settings, \
                receipt and retained backups before another change.
                """
            case .cleanupFailed(let path, let detail): return """
                The configuration was saved, but its previous file remains at \(path): \(detail). Inspect both files before removing the previous \
                file.
                """
            case .removalFailed(let path, let displaced, let detail):
                return """
                    Configuration removal failed: \(detail). The file was moved from \(path) to \(displaced); either path may now exist. Inspect \
                    both paths before another change.
                    """
            case .publicationUnconfirmed(let path): return """
                The configuration replacement was published, but a concurrent host save could not be reconciled. Both versions are preserved, \
                including \(path). Inspect both files and repair the current configuration before another change.
                """
            }
        }
    }

    public static let maximumConfigurationBytes = 4 * 1_048_576
    final class Replaced: Sendable { let helper = Mutex<String?>(nil) }

    public struct Operation: Sendable {
        let checking: Bool?
        let repairingPeer: String?
        let replaced = Replaced()
        public init(checking: Bool? = nil, repairingPeer: String? = nil) {
            self.checking = checking
            self.repairingPeer = repairingPeer
        }
    }

    static func checkEntry(configuration: AgentHostConfigWriter.Operation, _ existing: String?, expected: String, json: Bool, at: String) throws -> Bool {
        guard let existing else {
            if configuration.checking == true { throw Failure.unparsable(
                "missing connector at \(at); connect this host after reviewing host.configPath/format with agent.recipe") }
            return false
        }
        // An exact entry needs no write; ownership permits reconciling a moved installation.
        let a = json ? try JSONSerialization.jsonObject(with: Data(existing.utf8)) as? NSDictionary : nil
        let b = json ? try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary : nil
        let same = json ? a != nil && a == b
            : existing.trimmingCharacters(in: .whitespacesAndNewlines) == expected.trimmingCharacters(in: .whitespacesAndNewlines)
        if same { return true }
        func identity(_ text: String, value: NSDictionary?) throws -> (command: String?, peerID: String?) {
            if json {
                return ((value?["command"] ?? value?["cmd"]) as? String,
                        ((value?["envs"] ?? value?["env"]) as? [String: Any])?[AgentHostDirectory.peerIDVariable] as? String)
            }
            return try TOMLEntrySplice.fields(Data(text.utf8), name: AgentHostDirectory.entryName)
        }
        let old = try identity(existing, value: a), new = try identity(expected, value: b)
        guard let peer = new.peerID, !peer.isEmpty, old.peerID == peer,
              configuration.repairingPeer == nil || configuration.repairingPeer == peer else {
            let helper = old.command ?? "no command"
            guard configuration.checking == nil else {
                throw Failure.staleEntry(at: at, helper: helper, gone: !FileManager.default.isExecutableFile(atPath: helper))
            }
            configuration.replaced.helper.withLock { $0 = helper }
            return false
        }
        if configuration.checking != nil {
            throw ToolFailureError("This contact's connector at \(at) needs reconciliation. Connect it again to update its owned entry.",
                effects: .none, owner: at, nextCall: ToolFailureError.call("app", ["action": .string("agent.connect"),
                    "args": .object(["name": .string("peer:" + peer)])]))
        }
        return false
    }

    public struct Outcome: Sendable, Equatable {
        public let path: String
        public let backupPath: String?
        public let removed: Bool
        public var replacedInstall: String? = nil
    }


    public static func writeJSONEntry(configuration: AgentHostConfigWriter.Operation,
        path: String, name: String, entryJSON: String, backupRecordURL: URL,
        containerKey: String = "mcpServers", comments: Bool = false, trailingCommas: Bool = true
    ) throws -> Outcome {
        let object = try JSONSerialization.jsonObject(with: Data(entryJSON.utf8)) as? [String: Any]
        let command = object?["command"] as? String
        let peerID = (object?["env"] as? [String: Any])?[AgentHostDirectory.peerIDVariable] as? String
        return try edit(configuration: configuration, path: path, backupRecordURL: backupRecordURL, initial: Data("{}".utf8),
            ownership: { data in
                guard let command, let peerID else { return nil }
                return JSONOwnership(command: command, peerID: peerID, name: name,
                    original: nil, originalMember: nil)
            }) { data, configuration in
            if try checkEntry(configuration: configuration, JSONEntrySplice.entry(data, name: name, containerKey: containerKey,
                comments: comments, trailingCommas: trailingCommas)?.value, expected: entryJSON, json: true, at: path + ":" + containerKey + "."
                    + name) { return nil }
            return try JSONEntrySplice.upsert(data, name: name, entryJSON: entryJSON, containerKey: containerKey, comments: comments,
                trailingCommas: trailingCommas)
        }
    }

    public static func removeJSONEntry(configuration: AgentHostConfigWriter.Operation, path: String, name: String, backupRecordURL: URL,
                                       containerKey: String = "mcpServers", comments: Bool = false, trailingCommas: Bool = true,
                                       peerID: String? = nil) throws -> Outcome {
        let owner = try backupRecords(at: backupRecordURL).last?.jsonOwnership
        if let peerID {
            guard let owner, owner.peerID == peerID else {
                throw Failure.unparsable("ownership receipt \(backupRecordURL.path) is missing or names another peer; settings at \(path) were preserved")
            }
        }
        return try edit(configuration: configuration, path: path, backupRecordURL: backupRecordURL, removing: true, cleanupBackups: peerID == nil) { data, _ in
            if let owner {
                return try JSONEntrySplice.disconnect(data, owner: owner, containerKey: containerKey,
                comments: comments, trailingCommas: trailingCommas)
            }
            return try JSONEntrySplice.remove(data, name: name, containerKey: containerKey, comments: comments, trailingCommas: trailingCommas)
        }
    }

    public static func writeTOMLEntry(configuration: AgentHostConfigWriter.Operation,
        path: String, name: String, entryTOML: String, backupRecordURL: URL
    ) throws -> Outcome {
        let identity = try TOMLEntrySplice.identity(Data(entryTOML.utf8), name: name)
        return try edit(configuration: configuration, path: path, backupRecordURL: backupRecordURL, initial: Data(), tomlOwnership: { data in
            guard let identity else { return nil }
            return JSONOwnership(command: identity.command, peerID: identity.peerID, name: name,
                original: nil)
        }) { data, configuration in
            if try checkEntry(configuration: configuration, TOMLEntrySplice.entry(data, name: name), expected: entryTOML, json: false, at: path
                + ":mcp_servers." + name) { return nil }
            return try TOMLEntrySplice.upsert(data, name: name, entryTOML: entryTOML)
        }
    }

    public static func removeTOMLEntry(configuration: AgentHostConfigWriter.Operation, path: String, name: String, backupRecordURL: URL,
        peerID: String? = nil) throws -> Outcome {
        let owner = try backupRecords(at: backupRecordURL).last?.tomlOwnership
        if let peerID {
            guard let owner, owner.peerID == peerID else {
                throw Failure.unparsable("ownership receipt \(backupRecordURL.path) is missing or names another peer; settings at \(path) were preserved")
            }
        }
        return try edit(configuration: configuration, path: path, backupRecordURL: backupRecordURL, removing: true, cleanupBackups: peerID == nil) { data, _ in
            if let owner { return try TOMLEntrySplice.disconnect(data, owner: owner) }
            return try TOMLEntrySplice.remove(data, name: name)
        }
    }


    static func edit(configuration: AgentHostConfigWriter.Operation,
        path: String, backupRecordURL: URL, removing: Bool = false, initial: Data? = nil, cleanupBackups: Bool = true,
        ownership: ((Data) throws -> JSONOwnership?)? = nil,
        tomlOwnership: ((Data) throws -> JSONOwnership?)? = nil,
        _ splice: (Data, Operation) throws -> (data: Data, replaced: Bool, removed: Bool)?
    ) throws -> Outcome {
        if configuration.checking != nil { _ = try backupRecords(at: backupRecordURL) }
        var info = stat()
        let missing = unsafe lstat(path, &info) != 0 && errno == ENOENT
        if missing && removing { return Outcome(path: path, backupPath: nil, removed: false) }
        let existing: Data
        let identity: FileIdentity?
        if missing, let initial { existing = initial; identity = nil }
        else { (existing, identity) = try read(path: path) }
        // Each edit owns its replacement receipt, even when one connection edits several files.
        let configuration = Operation(checking: configuration.checking, repairingPeer: configuration.repairingPeer)
        let replacing = configuration.replaced
        guard var result = try splice(existing, configuration) else {
            if removing && cleanupBackups { try removeBackups(path: path, recordURL: backupRecordURL) }
            return Outcome(path: path, backupPath: nil, removed: false)
        }
        guard result.data.count <= maximumConfigurationBytes else { throw Failure.tooLarge }
        if configuration.checking != nil { return Outcome(path: path, backupPath: nil, removed: false) }
        // Restore exact original spacing (including an originally absent section) only while the file still matches our write. Later host edits win.
        var restoreAbsence = false
        if removing, let record = try backupRecords(at: backupRecordURL).last,
           record.restoresOriginal == true, record.writtenDigest == SHA256Hex.of(existing), record.path.hasPrefix(path + ".") {
            let (original, identity) = try read(path: record.path)
            if identity == record.identity {
                result.data = original
                restoreAbsence = record.originallyAbsent == true
            }
        }
        if missing {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Retain the connect receipt until removal commits, including retries.
        let backup = removing ? nil : try writeBackup(path: path, data: existing, written: result.data,
                                     originallyAbsent: missing, restoresOriginal: !result.replaced,
                                     jsonOwnership: try ownership?(existing), tomlOwnership: try tomlOwnership?(existing), recordURL: backupRecordURL)
        // Recheck identity and bytes before rename so concurrent host or editor saves cannot be silently overwritten.
        if restoreAbsence {
            // Claim a private name BEFORE inspecting. Never unlink the host's pathname: it may already name a newer save by the time we delete.
            let claimed = path + ".nativeagent-removal-" + UUID().uuidString
            guard renamex_np(path, claimed, UInt32(RENAME_EXCL)) == 0 else { throw Failure.changedUnderneath }
            let current: Data
            let currentIdentity: FileIdentity
            do { (current, currentIdentity) = try read(path: claimed) }
            catch {
                // Exclusive restoration cannot overwrite a concurrent host save.
                if renamex_np(claimed, path, UInt32(RENAME_EXCL)) != 0 {
                    throw Failure.removalFailed(path: path, displaced: claimed,
                        detail: "Read failed: \(error.localizedDescription); restoring the original path failed: \(unsafe String(cString: strerror(errno))).")
                }
                throw error
            }
            do {
                if currentIdentity == identity, current == existing {
                    guard Darwin.unlink(claimed) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                } else if renamex_np(claimed, path, UInt32(RENAME_EXCL)) != 0 {
                    guard errno == EEXIST else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                    // Both versions belong to the host. Keep both files and splice only our entry out of the displaced version as well.
                    if let fresh = try splice(current, configuration) {
                        try replaceAtomically(path: claimed, data: fresh.data, unchangedSince: currentIdentity, original: current)
                    }
                }
                var now = stat()
                if unsafe lstat(path, &now) == 0 {
                    let (latest, latestIdentity) = try read(path: path)
                    if let fresh = try splice(latest, configuration) {
                        try replaceAtomically(path: path, data: fresh.data, unchangedSince: latestIdentity, original: latest)
                    }
                } else if errno != ENOENT {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            } catch {
                throw Failure.removalFailed(path: path, displaced: claimed, detail: error.localizedDescription)
            }
        } else {
            do {
                try replaceAtomically(path: path, data: result.data, unchangedSince: identity, original: existing)
            } catch let failure as Failure {
                // This error occurs after the validated swap committed; its displaced-file cleanup failed. Publish that committed write.
                if case .cleanupFailed = failure, let backup {
                    try commitBackup(backup, path: path, recordURL: backupRecordURL)
                }
                throw failure
            }
        }
        if let backup { try commitBackup(backup, path: path, recordURL: backupRecordURL) }
        if removing && cleanupBackups { try removeBackups(path: path, recordURL: backupRecordURL) }
        return Outcome(path: path, backupPath: backup?.record.path, removed: result.removed, replacedInstall: replacing.helper.withLock { $0 })
    }

    /// Compare both file identity and bytes immediately before rename.
    struct FileIdentity: Equatable, Codable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    static func read(path: String) throws -> (Data, FileIdentity) {
        let fd = unsafe Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            throw errno == ENOENT
                ? Failure.unreadable("it does not exist")
                : Failure.unreadable("it could not be opened")
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else {
            throw Failure.unreadable("it is not a regular file owned by you")
        }
        guard info.st_size <= off_t(maximumConfigurationBytes) else { throw Failure.tooLarge }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { unsafe Darwin.read(fd, $0.baseAddress, 65_536) }
            if count == 0 { break }
            // A read error cannot mean EOF, or a truncated configuration could replace the complete file.
            guard count > 0 || errno == EINTR else {
                throw Failure.unreadable("it could not be read to the end")
            }
            if count < 0 { continue }
            data.append(contentsOf: buffer[0..<count])
            guard data.count <= maximumConfigurationBytes else { throw Failure.tooLarge }
        }
        guard data.count == Int(info.st_size) else {
            throw Failure.unreadable("it changed size while it was being read")
        }
        return (data, FileIdentity(info))
    }


    private struct PreparedBackup {
        let record: BackupRecord
        let previous: [BackupRecord]
    }

    private static func writeBackup(path: String, data: Data, written: Data, originallyAbsent: Bool,
                                    restoresOriginal: Bool, jsonOwnership: JSONOwnership? = nil,
                                    tomlOwnership: JSONOwnership? = nil, recordURL: URL) throws -> PreparedBackup {
        let records = try backupRecords(at: recordURL)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        // Create the newest undo before removing older ones, including writes in the same second. Never overwrite a colliding file.
        let stem = path + "." + InstallPaths.current.name("nativeagent-backup") + "-" + formatter.string(from: Date())
        for attempt in 0..<64 {
            let backup = attempt == 0 ? stem : "\(stem)-\(attempt)"
            if write(data, to: backup) {
                do {
                    let (_, identity) = try read(path: backup)
                    let record = BackupRecord(path: backup, identity: identity, writtenDigest: SHA256Hex.of(written),
                                                originallyAbsent: originallyAbsent, restoresOriginal: restoresOriginal,
                                                jsonOwnership: jsonOwnership, tomlOwnership: tomlOwnership)
                    return PreparedBackup(record: record, previous: records)
                } catch {
                    _ = Darwin.unlink(backup)
                    throw error
                }
            }
        }
        throw Failure.backupFailed
    }

    private static func commitBackup(_ backup: PreparedBackup, path: String, recordURL: URL) throws {
        // Publish ownership only after replacement commits; failed replacement preserves prior receipts and prepared undo.
        do {
            try saveBackupRecords(backup.previous + [backup.record], at: recordURL)
            try removeBackups(path: path, recordURL: recordURL, keeping: backup.record.path)
        } catch {
            throw Failure.receiptFailed(path: recordURL.path, detail: error.localizedDescription)
        }
    }

    struct JSONOwnership: Codable {
        let command: String
        let peerID: String
        let name: String
        let original: String?
        var originalMember: String? = nil
    }

    struct BackupRecord: Codable {
        let path: String
        let identity: FileIdentity
        var writtenDigest: String?
        var originallyAbsent: Bool?
        var restoresOriginal: Bool?
        var jsonOwnership: JSONOwnership?
        var tomlOwnership: JSONOwnership?
    }

    static func backupRecords(at url: URL) throws -> [BackupRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do { return try JSONDecoder().decode([BackupRecord].self, from: Data(contentsOf: url)) }
        catch { throw Failure.unreadable("""
            ownership receipt \(url.path) must read as a BackupRecord array: \(error.localizedDescription). Restore that receipt before connecting \
            or verifying
            """) }
    }

    private static func saveBackupRecords(_ records: [BackupRecord], at url: URL) throws {
        try SwiftNativePersistenceCore.writeDataAtomicDurable(JSONEncoder().encode(records), to: url)
    }

    static func removeBackups(path: String, recordURL: URL, keeping: String? = nil) throws {
        let records = try backupRecords(at: recordURL)
        let prefix = path + "." + InstallPaths.current.name("nativeagent-backup") + "-"
        for record in records {
            guard record.path != keeping, record.path.hasPrefix(prefix),
                  String(record.path.dropFirst(prefix.count)).range(
                    of: #"^\d{8}T\d{6}Z(?:-[1-9]\d?)?$"#, options: .regularExpression
                  ) != nil else { continue }
            // A matching name is not ownership. Delete only a file we recorded creating, and leave replacements, symlinks and directories alone.
            var info = stat()
            guard unsafe lstat(record.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  FileIdentity(info) == record.identity else { continue }
            try FileManager.default.removeItem(atPath: record.path)
        }
        try saveBackupRecords(records.filter { $0.path == keeping }, at: recordURL)
    }

    static func replaceAtomically(path: String, data: Data, unchangedSince identity: FileIdentity?, original: Data? = nil) throws {
        var now = stat()
        let status = unsafe lstat(path, &now)
        guard identity == nil ? (status != 0 && errno == ENOENT)
                : (status == 0 && now.st_mode & S_IFMT == S_IFREG && FileIdentity(now) == identity) else {
            throw Failure.changedUnderneath
        }
        let temporary = path + ".nativeagent-tmp-" + UUID().uuidString
        guard write(data, to: temporary) else { throw Failure.writeFailed }
        var removeTemporary = true
        defer { if removeTemporary { _ = Darwin.unlink(temporary) } }
        guard let identity else {
            // A new destination must never replace a file another app just created.
            guard Darwin.link(temporary, path) == 0 else { throw Failure.changedUnderneath }
            return
        }
        // Swap keeps the host pathname present, including across a crash. The displaced file stays beside it until checked publication settles.
        let (beforeSwap, beforeSwapIdentity) = try read(path: path)
        guard beforeSwapIdentity == identity, original == nil || beforeSwap == original else { throw Failure.changedUnderneath }
        guard renamex_np(temporary, path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.changedUnderneath }
        removeTemporary = false
        do {
            let (current, currentIdentity) = try read(path: temporary)
            guard currentIdentity == identity, original == nil || current == original else { throw Failure.changedUnderneath }
        } catch {
            // Publication already happened. Keep both generations; never swap old bytes over a current or concurrently saved configuration.
            throw Failure.publicationUnconfirmed(temporary)
        }
        guard Darwin.unlink(temporary) == 0 else {
            throw Failure.cleanupFailed(path: temporary, detail: unsafe String(cString: strerror(errno)))
        }
    }

    /// Create-exclusive, owner-only and flushed before naming prevents truncated configuration after a crash. Settings and backups carry a connection key, so
    /// both require 0600 even if the original was readable by others.
    private static func write(_ data: Data, to path: String) -> Bool {
        let fd = unsafe Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var written = 0
        let ok: Bool = unsafe data.withUnsafeBytes { buffer -> Bool in
            guard let base = unsafe buffer.baseAddress else { return true }
            while written < data.count {
                let count = unsafe Darwin.write(fd, base.advanced(by: written), data.count - written)
                if count <= 0 { if errno == EINTR { continue }; return false }
                written += count
            }
            return true
        }
        let flushed = fsync(fd) == 0
        Darwin.close(fd)
        if ok && flushed { return true }
        _ = path.withCString { unsafe Darwin.unlink($0) }
        return false
    }

}
