import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ArchivedConversations.swift` | `ArchivedConversations`: the archive index held in memory; an archived conversation joins it as its row is written, and the file is read again only when something else moved it |

package struct ArchivedConversations: Sendable {
    package private(set) var rows: [[String: JSONValue]] = []
    package private(set) var latest: [String: [String: JSONValue]] = [:]
    package private(set) var transcripts = ChatSessionRetention.ArchiveTranscriptCatalog()
    package let conversations: SessionConversation

    private init(_ read: [[String: JSONValue]], dataRoot: URL, after known: ArchivedConversations? = nil) throws {
        if let known { (rows, latest, transcripts) = (known.rows, known.latest, known.transcripts) }
        let directory = dataRoot.appendingPathComponent("chat/archive/messages", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        for row in read {
            guard case .string(let id)? = row["id"], NativeAgentChatSessionID.normalizedPathComponent(id) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var file: URL?
            if case .string(let relative)? = row["messagesArchivePath"] {
                let named = dataRoot.appendingPathComponent(relative).standardizedFileURL
                guard named.resolvingSymlinksInPath().deletingLastPathComponent().path == directory.path else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                file = named
            }
            rows.append(row)
            latest[id] = row
            transcripts.take(id, file: file, isEmpty: row["messageCount"] == .int(0))
        }
        conversations = SessionConversation(rows: rows)
    }

    private struct Held: Sendable {
        let place: UInt64
        let stamp: SnapshotTailOpLog.FileStamp
        let value: ArchivedConversations
    }
    private static let held = Mutex<[String: Held]>([:])

    private static func hold(_ value: ArchivedConversations, _ stamp: SnapshotTailOpLog.FileStamp, place: UInt64, for index: URL) {
        held.withLock { held in
            if let newer = held[index.path], newer.place > place { return }
            held[index.path] = Held(place: place, stamp: stamp, value: value)
        }
    }

    private static func index(in dataRoot: URL) -> URL {
        dataRoot.standardizedFileURL.appendingPathComponent("chat/archive/sessions.jsonl")
    }

    private static func folder(of index: URL) -> FolderPlace {
        FolderPlace.at(index.deletingLastPathComponent(), apart: [index.lastPathComponent])
    }

    package static func now(dataRoot: URL) throws -> ArchivedConversations {
        let index = index(in: dataRoot), folder = folder(of: index)
        while true {
            let place = folder.now(index.lastPathComponent)
            let known = held.withLock { $0[index.path] }
            if let known, known.place == place { return known.value }
            let stamp = SnapshotTailOpLog.fileStamp(index)
            if let known, known.stamp == stamp {
                hold(known.value, known.stamp, place: place, for: index)
                return known.value
            }
            let value = try read(index, dataRoot: dataRoot)
            guard let stamp else { return value }
            guard SnapshotTailOpLog.fileStamp(index) == stamp else { continue }
            hold(value, stamp, place: place, for: index)
            return value
        }
    }

    private static func read(_ index: URL, dataRoot: URL) throws -> ArchivedConversations {
        var rows: [[String: JSONValue]] = []
        try ContactThread.visitBatches(at: index) { batch in
            let committed = batch.lastIndex(of: ContactThread.transcriptLineFeed) ?? batch.startIndex
            for line in batch[..<committed].split(separator: ContactThread.transcriptLineFeed) {
                guard case .object(let row) = try JSONValue.parse(Data(line)) else { throw CocoaError(.fileReadCorruptFile) }
                rows.append(row)
            }
        }
        return try ArchivedConversations(rows, dataRoot: dataRoot)
    }

    static func append(_ row: [String: JSONValue], dataRoot: URL) throws {
        let index = index(in: dataRoot), folder = folder(of: index)
        let before = SnapshotTailOpLog.fileStamp(index)
        defer { folder.moved(index.lastPathComponent) }
        try ChatSessionRetention.dropUnfinishedArchiveAppend(at: index)
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try DurableFiles.appendOwnedBytes(Data((JSONValue.object(row).serialize(pretty: false) + "\n").utf8), to: index, durable: true)
        guard let before, let known = held.withLock({ $0[index.path] }), known.stamp == before,
              let after = SnapshotTailOpLog.fileStamp(index),
              let value = try? ArchivedConversations([row], dataRoot: dataRoot, after: known.value) else { return }
        hold(value, after, place: folder.now(index.lastPathComponent), for: index)
    }
}
