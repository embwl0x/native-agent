import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TrustBackupPersistence+RestoreNotice.swift` | What a restore says: the launch alert's standing and action, withdrawal of an untouched staged restore bound to its transaction, and one settled notice to the agent and one Inbox row per transaction in owner words over known scope names |

extension TrustBackupPersistence {
    public static func stagedRestoreStanding(dataRoot root: URL) -> (action: String, withdrawable: UUID?) {
        let path = Self.backupRestoreIntentPath(dataRoot: root)
        let intent: NativeBackupRestoreIntent
        do {
            guard try Self.pathEntryExists(path) else { return ("Fix what is named above, then open NativeAgent again.", nil) }
            intent = try Self.readRestoreIntent(at: path)
        } catch {
            return ("""
                The staged restore at \(path.path) could not be read. It and every backup were kept. Make that file readable, then open \
                NativeAgent again.
                """, nil)
        }
        guard intent.state == .applying else {
            return ("""
                Nothing current was replaced. Withdraw Restore removes only this staged restore (\(intent.transactionID.uuidString.lowercased())) \
                and opens NativeAgent on the current data; the backup stays available to restore later. Quit keeps the restore staged: fix \
                what is named above and it continues when NativeAgent opens.
                """, intent.begun?.isEmpty != false ? intent.transactionID : nil)
        }
        if (try? Self.pathEntryExists(Self.restoreReceiptPath(intent, dataRoot: root))) == true {
            return ("""
                The restore finished, but NativeAgent could not record that it did. Fix what is named above and open NativeAgent again: it \
                records the restore and opens.
                """, nil)
        }
        return ("""
            Replacement had begun, so the restore only goes forward: fix what is named above and open NativeAgent again to continue it. The \
            data from before the restore is kept in its safety backup.
            """, nil)
    }

    public static func withdrawStagedRestore(dataRoot root: URL, transaction: UUID) async throws {
        let path = Self.backupRestoreIntentPath(dataRoot: root)
        let intent = try Self.readRestoreIntent(at: path)
        guard intent.transactionID == transaction, intent.state == .staged, intent.begun?.isEmpty != false else {
            throw Self.backupError(code: 409, "The staged restore changed after the alert or its replacement has begun; nothing was withdrawn.")
        }
        try await Attention.postChecked(Happening(.body, subject: "backup:restore", door: "stem", who: "self", words: """
            The user withdrew a staged restore before anything was replaced; your life goes on from where it was.
            """, once: "backup:withdraw:" + transaction.uuidString.lowercased(), settled: true), dataRoot: root)
        try FileManager.default.removeItem(at: path)
        try DurableFiles.syncDirectory(path.deletingLastPathComponent())
    }

    static func tellRestored(_ result: BackupRestoreResult, transaction: UUID, dataRoot root: URL) async throws {
        func named(_ paths: [String]?) -> String {
            Self.scopeNames(for: (paths ?? []).filter(Self.backupRelativePaths.contains)).joined(separator: ", ")
        }
        let restored = "Restored: " + named(result.restored) + "."
        let kept = named(result.kept)
        var exceptions: [String] = []
        if !kept.isEmpty { exceptions.append("Kept as it was, because its evidence could not be merged: \(kept).") }
        if result.notKept?.contains("telegram") == true {
            exceptions.append("Not kept: the Telegram bot token this Mac held. If Telegram does not connect, choose Enter bot token in "
                + "its row in Mac · Control → Connectors, then enable Telegram.")
        }
        let whole = exceptions.isEmpty
        let id = transaction.uuidString.lowercased()
        try await Attention.postChecked(Happening(.body, subject: "backup:restore", door: "stem", who: "self",
            words: (["Your life was restored from a backup" + (whole ? "; everything in it was carried." : ".")] + exceptions).joined(separator: " "),
            once: "backup:restore:" + id, shows: restored, settled: true), dataRoot: root)
        try await ForPerson.at(root).tell(Matter(id: "backup-restore:" + id, form: whole ? .done : .words, from: "backup_restore",
            title: "Backup restored",
            summary: whole ? "Everything in the backup was restored." : exceptions.joined(separator: " "),
            words: ([restored] + exceptions).joined(separator: "\n\n")), doors: [])
    }
}
