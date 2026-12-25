import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import CryptoKit
import os
// Blueprint: | `ChatSessionRetention+ArchiveHistory.swift` | Checked archive restoration under index → transcript locks, the drawings of the conversation's views with it |

extension ChatSessionRetention {
    package static func dropUnfinishedArchiveAppend(at index: URL) throws {
        let bytes: Data
        do { bytes = try Data(contentsOf: index, options: .mappedIfSafe) } catch CocoaError.fileReadNoSuchFile { return }
        guard let last = bytes.last, last != 10 else { return }
        let keep = bytes.lastIndex(of: 10).map { $0 + 1 } ?? bytes.startIndex
        let handle = try FileHandle(forWritingTo: index)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(keep))
        try handle.synchronize()
    }

    package static func archiveIndexRows(dataRoot: URL) throws -> [[String: JSONValue]] {
        try ArchivedConversations.now(dataRoot: dataRoot).rows
    }

    package struct ArchiveTranscriptCatalog: Sendable {
        package private(set) var files: [String: [URL]] = [:]
        package private(set) var sessionIDs: Set<String> = []
        package private(set) var unavailableSessionIDs: Set<String> = []

        mutating func take(_ id: String, file: URL?, isEmpty: Bool) {
            sessionIDs.insert(id)
            guard let file else {
                if !isEmpty { unavailableSessionIDs.insert(id) }
                return
            }
            files[id, default: []].removeAll { $0 == file }
            files[id, default: []].insert(file, at: 0)
        }
    }

    package static func archiveTranscriptCatalog(dataRoot: URL) throws -> ArchiveTranscriptCatalog {
        try ArchivedConversations.now(dataRoot: dataRoot).transcripts
    }

    public static func archivedTranscripts(dataRoot: URL) throws -> [String: [URL]] {
        try archiveTranscriptCatalog(dataRoot: dataRoot).files
    }

    public static func transcriptFiles(
        dataRoot: URL, sessionId: String? = nil, prefix: String = "", archived: [String: [URL]]
    ) throws -> [(String, URL)] {
        let messages = dataRoot.appendingPathComponent("chat/messages", isDirectory: true)
        if let sessionId {
            guard let id = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let hot = messages.appendingPathComponent("\(id).jsonl")
            let cold = archived[id] ?? []
            return ((FileManager.default.fileExists(atPath: hot.path) || cold.isEmpty ? [hot] : []) + cold)
                .map { (id, $0) }
        }
        let hot: [URL]
        do {
            let files = try FileManager.default.contentsOfDirectory(
                at: messages, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension == "jsonl" && $0.lastPathComponent.hasPrefix(prefix) }
            let dated: [(url: URL, at: Date)] = files.map {
                ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? transcriptModifiedDate($0) ?? .distantPast)
            }
            hot = dated.sorted { $0.at == $1.at ? $0.url.lastPathComponent < $1.url.lastPathComponent : $0.at > $1.at }.map(\.url)
        } catch CocoaError.fileReadNoSuchFile { hot = [] }
        let coldDated: [(id: String, files: [URL], at: Date)] = archived.filter { $0.key.hasPrefix(prefix) }
            .map { ($0.key, $0.value, $0.value.first.flatMap(transcriptModifiedDate) ?? .distantPast) }
        let cold: [(String, URL)] = coldDated.sorted { $0.at == $1.at ? $0.id < $1.id : $0.at > $1.at }
            .flatMap { entry in entry.files.map { (entry.id, $0) } }
        return hot.map { ($0.deletingPathExtension().lastPathComponent, $0) } + cold
    }

    @concurrent public static func restoreArchivedRow(
        sessionId: String,
        dataRoot: URL
    ) async throws -> [String: JSONValue]? {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let chat = dataRoot.appendingPathComponent("chat", isDirectory: true)
        guard var row = try ArchivedConversations.now(dataRoot: dataRoot).latest[sessionId] else { return nil }
        let relative: String?
        if case .string(let path)? = row["messagesArchivePath"] { relative = path }
        else if row["messageCount"] == .int(0) { relative = nil }
        else {
            throw PersistenceCoreError.ioFailure("The archived conversation has no transcript path. Its saved history must be repaired before opening it.")
        }
        let archivedBytes: Data
        do { archivedBytes = try relative.map { try Data(contentsOf: dataRoot.appendingPathComponent($0)) } ?? Data() }
        catch {
            throw PersistenceCoreError.ioFailure(
                """
                    The archived conversation’s transcript could not be read: \(error.localizedDescription). Its saved history must be \
                    repaired before opening it.
                    """)
        }
        let messagesPath = chat
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeSessionId).jsonl")
        try await DurableFiles.withFileLock(messagesPath) {
            let hot: Data
            do { hot = try Data(contentsOf: messagesPath) }
            catch CocoaError.fileReadNoSuchFile { hot = Data() }
            let archived = ContactThread.closed(archivedBytes), standing = ContactThread.closed(hot)
            if !archived.isEmpty, standing.starts(with: archived) { return }
            try DurableFiles.writeDataAtomicDurable(archived + standing, to: messagesPath)
        }
        if let relative { restoreViews(of: safeSessionId, beside: dataRoot.appendingPathComponent(relative), dataRoot: dataRoot) }
        for key in ["archivedBy", "retentionArchivedAt", "retentionReason", "messagesArchivePath"] {
            row.removeValue(forKey: key)
        }
        row["archived"] = .bool(false)
        return row
    }

    private static func restoreViews(of session: String, beside messages: URL, dataRoot: URL) {
        let archived = archivedViews(beside: messages, dataRoot: dataRoot), files = FileManager.default
        guard let folder = DataRootPaths.chatViews(of: session, in: dataRoot), files.fileExists(atPath: archived.path) else { return }
        carryViews(from: archived, to: folder, moving: false, session: session)
    }

}
