import Darwin
import Foundation
import GRDB
import PersistenceCore
import SQLite3
import SenseCore
// Blueprint: | `LifeCapture+Databases.swift` | My moments and my mind held at one instant with the writes still owed to them, and every database copy left as one file that checks out |

extension LifeCapture {
    private static let experiences = "experiences/experiences.sqlite"
    private static let cognition = "cognition/cognition.sqlite"
    private static let owed = ["experiences/owed_writes.jsonl", "experiences/owed_writes.held.jsonl"]

    private struct Hold: Sendable {
        var experiences: DatabaseSnapshot?
        var cognition: DatabaseSnapshot?
        var owed: [String: Data] = [:]
        var taken: Set<String> = []
    }

    private static func isFile(_ path: String, in root: URL) throws -> Bool {
        guard let info = try CopyFiles.entry(root.appendingNativeRelativePath(path)) else { return false }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CopyFiles.error(422, "\(path) is not a file, so it could not be copied.") }
        return true
    }

    func holdAttention(_ folders: Set<String>) async throws {
        let store = ExperienceStore.at(root)
        let root = root
        var hold = try await store.withWritesHeld { () throws -> Hold in
            var now = Hold()
            if folders.contains("experiences") {
                if try Self.isFile(Self.experiences, in: root) { now.experiences = try store.offDiskSnapshot() }
                now.taken.insert(Self.experiences)
                for path in Self.owed {
                    if try Self.isFile(path, in: root) { now.owed[path] = try Data(contentsOf: root.appendingNativeRelativePath(path)) }
                    now.taken.insert(path)
                }
            }
            if folders.contains("cognition") {
                if try Self.isFile(Self.cognition, in: root) {
                    var configuration = Configuration()
                    configuration.readonly = true
                    configuration.busyMode = .immediateError
                    configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA busy_timeout = 0") }
                    now.cognition = try DatabasePool(path: root.appendingNativeRelativePath(Self.cognition).path, configuration: configuration)
                        .makeSnapshot()
                }
                now.taken.insert(Self.cognition)
            }
            return now
        }
        taken.formUnion(hold.taken)
        if let cognition = hold.cognition {
            let queue = try DatabaseQueue(path: try privateFile(Self.cognition).path)
            try cognition.backup(to: queue, pagesPerStep: 1_024) { _ in try Task.checkCancellation() }
            try queue.close()
            hold.cognition = nil
            settleHeld(Self.cognition, database: true)
        }
        if let experiences = hold.experiences {
            try ExperienceStore.exportOffDiskBackup(from: experiences, to: try privateFile(Self.experiences))
            hold.experiences = nil
            settleHeld(Self.experiences, database: true)
        }
        for (path, bytes) in hold.owed {
            try bytes.write(to: try privateFile(path))
            settleHeld(path, database: false)
        }
    }

    private func settleHeld(_ path: String, database: Bool) {
        if database { databases.append(path) }
        staged.append((path, nil, 0o600))
    }

    private func privateFile(_ path: String) throws -> URL {
        let file = data.appendingNativeRelativePath(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = unsafe Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: true).close()
        return file
    }

    func leaveJournals() throws {
        for path in databases {
            let database = data.appendingNativeRelativePath(path)
            func answers(_ sql: String, _ expected: String) throws {
                var db: OpaquePointer?
                defer { unsafe sqlite3_close_v2(db) }
                var statement: OpaquePointer?
                defer { unsafe sqlite3_finalize(statement) }
                guard unsafe sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                      unsafe sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
                      unsafe sqlite3_step(statement) == SQLITE_ROW,
                      let text = unsafe sqlite3_column_text(statement, 0),
                      unsafe String(cString: text).lowercased() == expected else {
                    throw CopyFiles.error(500, "The copy of \(path) does not check out as a database.")
                }
            }
            do {
                try answers("PRAGMA journal_mode=DELETE", "delete")
                try answers("PRAGMA quick_check", "ok")
            } catch {
                guard Self.isExtra(path) else { throw error }
                try discard(path)
                withheld.append(WithheldFile(path: path, reason: "it is damaged: its own check does not pass"))
            }
            for suffix in ["-wal", "-shm", "-journal"] {
                let sidecar = URL(fileURLWithPath: database.path + suffix)
                if try CopyFiles.exists(sidecar) { try FileManager.default.removeItem(at: sidecar) }
            }
        }
    }
}
