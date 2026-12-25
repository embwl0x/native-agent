import Foundation
import NativeAgentShared
import CryptoKit
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `ChatSessionRetention.swift` | Says which conversations are past their time (`pastTheirTime`: empty for a day, or past the newest 200, none protected or spared) and archives one, by whatever reason, under the index lock while its row is the one read then; acknowledged transcript bytes are preserved through one checked read, and the stills of its views, regular files of a showing's name within the size limit and no other, carried beside it, each original removed once its copy is there |

public enum ChatSessionRetention {
    public static let diskStorageOwner = DiskStorageOwner.retained(id: "chat", roots: ["chat"],
        policy: """
            Transcripts, archives and retained tool results are memory; Clean Up keeps them. Launch rebuilds the retained history search index. \
            chat.archive organizes conversations without reclaiming transcript bytes. No history erasure control is provided by this cleanup.
            """)

    public struct Past: Sendable {
        public let id: String
        fileprivate let row: [String: JSONValue]
        fileprivate let reason: ArchiveReason
    }

    @concurrent public static func pastTheirTime(dataRoot: URL, sparing: Set<String>,
                                                      contacts: @Sendable () throws -> [String]) async throws -> [Past] {
        let index = DataRootPaths.chatSessionIndex(in: dataRoot)
        return try await DurableFiles.withFileLock(index) {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: index), now = Date()
            if FileManager.default.fileExists(atPath: index.path) { pruneArchive(dataRoot: dataRoot, now: now, rows: rows) }
            guard rows.count > 200 || rows.contains(where: { isStaleEmpty($0, now: now) }) else { return [] }
            let protected = try resolvedProtectedSessionIds(dataRoot: dataRoot, rows: rows, contacts: contacts()).union(sparing)
            var active = 0
            return rows.compactMap { row in
                guard let id = row["id"]?.stringValue, !protected.contains(id) else { return nil }
                if isStaleEmpty(row, now: now) { return Past(id: id, row: row, reason: .staleEmpty) }
                active += 1
                return active > 200 ? Past(id: id, row: row, reason: .activeCap) : nil
            }
        }
    }

    @concurrent public static func archiveSession(id: String, past: Past? = nil, dataRoot: URL) async throws -> [String: JSONValue]? {
        guard NativeAgentChatSessionID.normalizedPathComponent(id) != nil else { return nil }
        let index = dataRoot.appendingPathComponent("chat/sessions.json")
        return try await DurableFiles.withFileLock(index) {
            var rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: index)
            guard let row = rows.first(where: { $0["id"] == .string(id) }), past == nil || past?.row == row else { return nil }
            guard let archived = try archive(row: row, reason: past?.reason ?? .manual, dataRoot: dataRoot, now: Date(), commitIndexRemoval: {
                try ChatSessionIndexFile.removeArchivedRow(row, from: &rows, at: index)
            }) else {
                if past != nil { return nil }
                throw PersistenceCoreError.ioFailure(
                    "The conversation is busy; its transcript and active row were left in place. Archive it when its writer finishes.")
            }
            return archived
        }
    }

    fileprivate enum ArchiveReason: String {
        case activeCap = "active_cap"
        case staleEmpty = "stale_empty"
        case manual
    }

    private static func resolvedProtectedSessionIds(
        dataRoot: URL,
        rows: [[String: JSONValue]],
        contacts: [String]
    ) throws -> Set<String> {
        var protected: Set<String> = []
        protected.formUnion(try macPinnedChatSessionIds(dataRoot: dataRoot))
        protected.formUnion(try ConversationAnchor.protectedSessionIds(dataRoot: dataRoot))
        protected.formUnion(try doorMappedSessionIds(dataRoot: dataRoot))
        protected.formUnion(try contactSessionIds(owners: ["codex", "claude", "omp"] + contacts, rows: rows))
        return protected
    }

    package static let contactPrefix = "agent-"

    public static func contactSessionPrefix(owner: String) -> String {
        let digest = SHA256.hash(data: Data(owner.utf8))
        return contactPrefix + SHA256Hex.encode(digest).prefix(12) + "-"
    }

    private static func contactSessionIds(owners: [String], rows: [[String: JSONValue]]) throws -> Set<String> {
        var ids = Set(owners.map { contactSessionPrefix(owner: $0) + ContactCaller.shared(peer: $0) })
        let prefixes = owners.map { ($0, contactSessionPrefix(owner: $0)) }
        for case .string(let id)? in rows.map({ $0["id"] }) {
            for (owner, prefix) in prefixes where id.hasPrefix(prefix) {
                guard let caller = ContactCaller(conversation: String(id.dropFirst(prefix.count)), peer: owner) else { continue }
                if try caller.isLive() { ids.insert(id) }
            }
        }
        return ids
    }

    private static func doorMappedSessionIds(dataRoot: URL) throws -> Set<String> {
        var ids = Set<String>()
        for (door, key) in [("telegram", "chats"), ("slack", "sessions")] {
            let path = dataRoot
                .appendingPathComponent(door, isDirectory: true)
                .appendingPathComponent("session_map.json")
            let data: Data
            do { data = try Data(contentsOf: path) }
            catch CocoaError.fileReadNoSuchFile { continue }
            guard case .object(let root) = try JSONValue.parse(data),
                  case .object(let entries)? = root[key] else {
                throw PersistenceCoreError.ioFailure("I couldn’t read the \(door) conversation map. I’ve left your conversations in place.")
            }
            for case .object(let entry) in entries.values {
                if case .string(let id)? = entry["activeSessionId"] {
                    ids.insert(id.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
        return ids
    }

    private static func archive(
        row: [String: JSONValue],
        reason: ArchiveReason,
        dataRoot: URL,
        now: Date,
        commitIndexRemoval: () throws -> Void
    ) throws -> [String: JSONValue]? {
        guard case .string(let sessionId)? = row["id"],
              let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            return nil
        }

        let messagesPath = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeSessionId).jsonl")
        let archiveIndex = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("archive", isDirectory: true)
            .appendingPathComponent("sessions.jsonl")
        var baseArchivedRow = row
        baseArchivedRow["archived"] = .bool(true)
        baseArchivedRow["archivedBy"] = .string(reason == .manual ? "mac_chat" : "chat_session_retention")
        if reason == .manual {
            baseArchivedRow["archivedAt"] = .string(NativeTimestampFormat.plainZulu(now))
        } else {
            baseArchivedRow["retentionArchivedAt"] = .string(NativeTimestampFormat.fractionalZulu(now))
            baseArchivedRow["retentionReason"] = .string(reason.rawValue)
        }

        let archived = try CredentialFileLock.tryWithLock(messagesPath) { () throws -> [String: JSONValue]? in
            if reason != .staleEmpty, ChatSessionIndexFile.hasPendingTranscriptIndexSync(at: messagesPath) {
                return nil
            }
            let bytes: Data
            do { bytes = try admittedTranscript(messagesPath, row: row) }
            catch {
                nativeLog("[retention] %@ stays among the active conversations: its row records messages its transcript does not hold: %@", sessionId,
                          error.localizedDescription)
                if reason == .manual { throw error }
                return nil
            }
            if reason == .staleEmpty, transcriptIsNonEmpty(bytes) {
                return nil
            }
            if reason == .activeCap, transcriptModifiedDate(messagesPath) != nil {
                guard let version = ChatSessionIndexFile.transcriptVersion(at: messagesPath),
                      row[ChatSessionIndexFile.acknowledgedTranscriptKey] == version else {
                    return nil
                }
            }
            var archivedMessagesPath: URL?
            var archivedRow = baseArchivedRow
            var reused = false
            let hotExists = FileManager.default.fileExists(atPath: messagesPath.path)
            if reason == .manual, let latest = try ArchivedConversations.now(dataRoot: dataRoot).latest[sessionId],
               case .string(let relative)? = latest["messagesArchivePath"] {
                var comparable = latest
                comparable.removeValue(forKey: "messagesArchivePath")
                comparable["archivedAt"] = baseArchivedRow["archivedAt"]
                let existing = dataRoot.appendingPathComponent(relative)
                if comparable == baseArchivedRow, try Data(contentsOf: existing) == bytes {
                    archivedRow = latest
                    archivedMessagesPath = existing
                    reused = true
                }
            }
            if !reused {
                let archiveDir = DataRootPaths.chatDirectory(in: dataRoot)
                    .appendingPathComponent("archive", isDirectory: true)
                    .appendingPathComponent("messages", isDirectory: true)
                try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)
                let destination = try uniqueArchivePath(directory: archiveDir, safeSessionId: safeSessionId, now: now)
                try DurableFiles.writeDataAtomicDurable(bytes, to: destination)
                archivedMessagesPath = destination
                archivedRow["messagesArchivePath"] = .string(relativePath(destination, under: dataRoot))
            }

            let indexRowWritten = try CredentialFileLock.tryWithLock(archiveIndex) {
                if !reused { try ArchivedConversations.append(archivedRow, dataRoot: dataRoot) }
                return true
            }
            guard indexRowWritten == true else {
                if let archivedMessagesPath, !reused {
                    try? FileManager.default.removeItem(at: archivedMessagesPath)
                }
                return nil
            }

            try commitIndexRemoval()
            if hotExists {
                do { try FileManager.default.removeItem(at: messagesPath) }
                catch { ModuleLog.app("[retention] archived %@ but its live copy remains: %@", sessionId, error.localizedDescription) }
            }
            if let archivedMessagesPath { archiveViews(of: safeSessionId, beside: archivedMessagesPath, dataRoot: dataRoot) }
            return archivedRow
        }
        return archived ?? nil
    }

    private static func archiveViews(of session: String, beside messages: URL, dataRoot: URL) {
        guard let views = DataRootPaths.chatViews(of: session, in: dataRoot), FileManager.default.fileExists(atPath: views.path) else { return }
        carryViews(from: views, to: archivedViews(beside: messages, dataRoot: dataRoot), moving: true, session: session)
    }

    static func carryViews(from source: URL, to destination: URL, moving: Bool, session: String) {
        let files = FileManager.default
        do {
            guard try files.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeDirectory else { return }
            try files.createDirectory(at: destination, withIntermediateDirectories: true)
            for still in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                let target = destination.appendingPathComponent(still.lastPathComponent)
                guard still.pathExtension == "json", UUID(uuidString: still.deletingPathExtension().lastPathComponent) != nil,
                      moving || !files.fileExists(atPath: target.path) else { continue }
                do {
                    let handle = try DurableFiles.openRegularFeed(still)
                    defer { try? handle.close() }
                    let bytes = try handle.read(upToCount: ViewDrawing.byteLimit + 1) ?? Data()
                    guard bytes.count <= ViewDrawing.byteLimit else { continue }
                    _ = try DurableFiles.atomicWrite(bytes, to: target, privateFile: true)
                    if moving { try files.removeItem(at: still) }
                } catch { ModuleLog.app("[retention] %@ keeps a view where it was: %@", session, error.localizedDescription) }
            }
            if moving { rmdir(source.path) }
        } catch { ModuleLog.app("[retention] %@ keeps its views where they were: %@", session, error.localizedDescription) }
    }

    static func archivedViews(beside messages: URL, dataRoot: URL) -> URL {
        DataRootPaths.chatDirectory(in: dataRoot).appendingPathComponent("archive/views", isDirectory: true)
            .appendingPathComponent(messages.deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    private static func admittedTranscript(_ path: URL, row: [String: JSONValue]) throws -> Data {
        let bytes: Data
        do { bytes = try Data(contentsOf: path) } catch CocoaError.fileReadNoSuchFile { bytes = Data() }
        guard transcriptIsNonEmpty(bytes) || messageCount(row) == 0 else {
            throw PersistenceCoreError.ioFailure(
                "The conversation's index records messages but its transcript is missing or empty; it stays in place until its history is repaired.")
        }
        return bytes
    }

    private static func transcriptIsNonEmpty(_ data: Data) -> Bool {
        if data.first == UInt8(ascii: "{") { return true }
        return String(decoding: data, as: UTF8.self).unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    static func transcriptModifiedDate(_ path: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date
    }

    private static func isStaleEmpty(
        _ row: [String: JSONValue],
        now: Date
    ) -> Bool {
        guard row["workOpening"] == nil, messageCount(row) <= 0,
              let stamp = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(row["updatedAt"]?.stringValue) ?? NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(row["createdAt"]?.stringValue) else {
            return false
        }
        return now.timeIntervalSince(stamp) >= 24 * 60 * 60
    }

    private static func messageCount(_ row: [String: JSONValue]) -> Int {
        switch row["messageCount"] {
        case .int(let value):
            return Int(value)
        case .double(let value):
            return Int(exactly: value.rounded(.towardZero)) ?? 0
        case .string(let value):
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        default:
            return 0
        }
    }

    private static func uniqueArchivePath(
        directory: URL,
        safeSessionId: String,
        now: Date
    ) throws -> URL {
        let preferred = directory.appendingPathComponent("\(safeSessionId).jsonl")
        guard FileManager.default.fileExists(atPath: preferred.path) else {
            return preferred
        }
        let stamp = NativeTimestampFormat.fractionalZulu(now)
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        var candidate = directory.appendingPathComponent("\(safeSessionId).\(stamp).jsonl")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(safeSessionId).\(stamp).\(counter).jsonl")
            counter += 1
        }
        return candidate
    }

    private static func relativePath(_ url: URL, under root: URL) -> String {
        let path = url.standardizedFileURL.path
        return NativeAgentWorkspaceRoot.relativePath(path, under: root.standardizedFileURL.path) ?? path
    }
}

