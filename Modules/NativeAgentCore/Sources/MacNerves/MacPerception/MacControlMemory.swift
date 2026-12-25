import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacControlMemory.swift` | `MacControlMemory`: the one store of what each app's controls did when pressed, one row a control over all versions, which an act writes as it settles and the first effect seen in a new version confirms or replaces, holding what the control last did apart from everything it ever did; a file that cannot be read is kept whole under its own name, said once, and learning starts again |

public actor MacControlMemory {
    public static let shared = MacControlMemory(
        directory: PersistenceCore.defaultDataRoot().appendingPathComponent("her_screen", isDirectory: true))

    static let rowsPerApp = 600

    private let directory: URL
    private var held: DatabaseQueue?
    private var kept: URL?

    public init(directory: URL) { self.directory = directory }

    private var file: URL { directory.appendingPathComponent("controls.sqlite") }

    private func queue() throws -> DatabaseQueue {
        if let held { return held }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let made: DatabaseQueue
        do { made = try prepared() }
        catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT || error.resultCode == .SQLITE_NOTADB {
            try setAside()
            made = try prepared()
        }
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: file.path)
        held = made
        return made
    }

    private func prepared() throws -> DatabaseQueue {
        var configuration = Configuration()
        configuration.busyMode = .timeout(2)
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS control (
                    app TEXT NOT NULL, window TEXT NOT NULL, handle TEXT NOT NULL,
                    at TEXT NOT NULL, did BLOB NOT NULL,
                    PRIMARY KEY (app, window, handle)
                ) WITHOUT ROWID
                """)
        }
        return queue
    }

    private func setAside() throws {
        let aside = directory.appendingPathComponent("controls.unreadable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: false)
        for ending in ["-wal", "-shm", "-journal", ""] where FileManager.default.fileExists(atPath: file.path + ending) {
            try FileManager.default.moveItem(atPath: file.path + ending, toPath: aside.appendingPathComponent(file.lastPathComponent).path + ending)
        }
        kept = aside
        nativeLog("Control memory could not be read. It is kept at %@, and learning starts again.", aside.path)
    }

    func saidDamage() -> String? {
        defer { kept = nil }
        return kept.map { "What I remembered of what controls do could not be read. It is kept at \($0.path), and I am learning again from here." }
    }

    func control(app: String, window: String, handle: String) throws -> MacKnownControl? {
        try queue().read { db in
            try Data.fetchOne(db, sql: "SELECT did FROM control WHERE app = ? AND window = ? AND handle = ?", arguments: [app, window, handle])
                .map { try JSONDecoder().decode(MacKnownControl.self, from: $0) }
        }
    }

    public func controls(app: String) throws -> [MacKnownControl] {
        try queue().read { db in
            try Data.fetchAll(db, sql: "SELECT did FROM control WHERE app = ? ORDER BY at DESC", arguments: [app])
                .map { try JSONDecoder().decode(MacKnownControl.self, from: $0) }
        }
    }

    @discardableResult
    func learn(_ seen: MacControlChange, byPointer: Bool, landed: Bool) throws -> Bool {
        let place = seen.pressed
        let known = try control(app: seen.app, window: place.window, handle: place.handle)
        let effect = seen.effect
        let same = !effect.isEmpty && known?.effect == effect
        var row = known ?? MacKnownControl(app: seen.app, version: seen.version, place: place, appeared: [], opened: false, deeds: [], effect: .init(),
                                           asked: nil, certain: false, byPointer: byPointer, landed: landed, presses: 0, at: "")
        if seen.version != nil, seen.version != row.version, !effect.isEmpty {
            row.version = seen.version
            row.certain = false
            if !same {
                row.appeared = []
                row.deeds = []
            }
        }
        if !seen.appeared.isEmpty { row.appeared = seen.appeared }
        if seen.opened {
            row.asked = seen.asked
            row.certain = row.certain || seen.certain
        }
        row.opened = seen.opened
        if !effect.isEmpty { row.effect = effect }
        row.deeds = MacKnownControl.Deed.allCases.filter { row.deeds.contains($0) || seen.deeds.contains($0) }
        row.byPointer = byPointer
        row.landed = landed
        row.presses = min(row.presses, Int.max - 1) + 1
        row.at = NativeTimestampFormat.plainZulu(Date())
        let written = row
        let data = try JSONEncoder().encode(written)
        try queue().write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO control (app, window, handle, at, did) VALUES (?, ?, ?, ?, ?)",
                arguments: [written.app, place.window, place.handle, written.at, data])
            try db.execute(sql: """
                DELETE FROM control WHERE app = ? AND (window, handle) NOT IN
                    (SELECT window, handle FROM control WHERE app = ? ORDER BY at DESC LIMIT ?)
                """, arguments: [written.app, written.app, Self.rowsPerApp])
        }
        return same
    }
}
