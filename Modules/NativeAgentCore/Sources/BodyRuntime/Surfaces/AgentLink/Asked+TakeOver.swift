import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Asked+TakeOver.swift` | The table made once, whole or not at all, from the five places these records stood in, before anything reads it; a record that does not read stands as an unreadable row that names its old place and is never done again, and the old places stay as they were |

extension Asked {
    static func shape(_ root: URL) -> RowStore.Shape {
        RowStore.Shape(table: "asked", schema: """
            CREATE TABLE asked(door TEXT NOT NULL, key TEXT NOT NULL, digest TEXT, state TEXT NOT NULL, at REAL NOT NULL,
                open INTEGER NOT NULL, until REAL, facts TEXT NOT NULL, answer TEXT, UNIQUE(door, key));
            CREATE INDEX asked_open ON asked(door) WHERE open;
            CREATE INDEX asked_state ON asked(door, state);
            CREATE INDEX asked_until ON asked(until) WHERE until IS NOT NULL;
            """) { db in
            try takeOver(root, into: db)
            try letAnswersGo(db)
        }
    }

    private static func takeOver(_ root: URL, into db: Database) throws {
        let replies = "codex-completion-lifecycle"
        let config = InstallPaths.current.bridgeConfigRoot(dataRoot: root)
        let places: [(door: Door, folder: URL, read: (String, Data) throws -> Kept)] = [
            (.message, root.appendingPathComponent("agents/peer-claims"), AgentContactTasks.earlierClaim),
            (.claudeReply, config.appendingPathComponent("claude-bridge/" + replies), ReplyCompletionLedger.earlier),
            (.contactReply, root.appendingPathComponent("agent-conversations/" + replies), ReplyCompletionLedger.earlier),
            (.humanReply, root.appendingPathComponent("chat/human-reply-delivery/" + replies), ReplyCompletionLedger.earlier),
            (.mirrorReply, root.appendingPathComponent("chat/anchor-mirror/" + replies), ReplyCompletionLedger.earlier),
            (.chat, root.appendingPathComponent("icloud/chat_transactions"), iCloudBridge.earlierChat),
            (.act, root.appendingPathComponent("mobile_snapshot_cache/transactions/mac"), MacSyncEngine.earlierAct),
        ]
        for place in places {
            for file in try records(in: place.folder) {
                let name = file.deletingPathExtension().lastPathComponent
                let row: Kept
                do { row = try place.read(name, Data(contentsOf: file)) }
                catch { row = lost(place.door, place.door == .act ? name.uppercased() : name, at: file.path, error) }
                try put(db, place.door, row)
            }
        }
        try takeTasks(root, into: db)
    }

    private static func records(in folder: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
        } catch let error as CocoaError where error.isFileAbsent { return [] }
    }

    private static func takeTasks(_ root: URL, into db: Database) throws {
        let file = root.appendingPathComponent("agents/a2a-receipts/outcomes.sqlite")
        let copy = url(root).deletingLastPathComponent().appendingPathComponent(".outcomes.sqlite")
        func clear() throws {
            for end in ["", "-journal"] where FileManager.default.fileExists(atPath: copy.path + end) {
                try FileManager.default.removeItem(atPath: copy.path + end)
            }
        }
        try clear()
        do { _ = try FileManager.default.attributesOfItem(atPath: file.path) }
        catch let error as CocoaError where error.isFileAbsent { return }
        for end in ["", "-journal"] where FileManager.default.fileExists(atPath: file.path + end) {
            try FileManager.default.copyItem(atPath: file.path + end, toPath: copy.path + end)
        }
        var saved: [(key: String, receipt: Data)] = []
        do {
            let earlier = try DatabaseQueue(path: copy.path)
            try earlier.read { old in
                let rows = try Row.fetchCursor(old, sql: "SELECT key, CAST(receipt AS BLOB) AS receipt FROM outcomes")
                while let row = try rows.next() { saved.append((row["key"], row["receipt"])) }
            }
            try earlier.close()
        } catch let error as DatabaseError where [ResultCode.SQLITE_CORRUPT, .SQLITE_NOTADB, .SQLITE_ERROR].contains(error.resultCode) {
            try put(db, .task, lost(.task, file.lastPathComponent, at: file.path, error))
        }
        for (key, receipt) in saved {
            let row: Kept
            do { row = try AgentContactTasks.earlierTask(key, receipt) }
            catch { row = lost(.task, key, at: file.path + ", record " + key, error) }
            try put(db, .task, row)
        }
        try clear()
    }

    private static func lost(_ door: Door, _ key: String, at place: String, _ error: any Error) -> Kept {
        nativeLog("[Asked] the %@ record at %@ does not read and stays there: %@", door.rawValue, place, String(describing: error))
        return Kept(key: key, state: unreadable, at: Date(), open: true, facts: place)
    }
}
