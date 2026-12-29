import Foundation
import Darwin
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `SessionHistoryReader+SearchHits.swift` | On the first exact read, keep the other hits from one script's search page while the authorized transcript revision holds |

extension SessionHistoryReader {
    final class SearchHits: ToolInvocationPart, Sendable {
        static let unset: SearchHits? = nil

        private struct File: Sendable {
            var wanted: Set<String> = []
            var revision: SnapshotTailOpLog.FileStamp?
            var stats: SessionHistoryReadStats?
            var rows: [String: (index: Int, message: HistoryChatMessage)] = [:]
        }

        private let page = Mutex<[URL: File]>([:])

        func replace(with hits: ArraySlice<ChatHistorySearchHit>) {
            var files: [URL: File] = [:]
            for hit in hits {
                if let id = hit.line.messageId { files[hit.file, default: File()].wanted.insert(id) }
            }
            page.withLock { $0 = files }
        }

        func keep(_ read: SessionHistoryReadResult, at file: URL, revision: SnapshotTailOpLog.FileStamp?) {
            guard let revision, var hit = page.withLock({ $0[file] }), ContactThread.regularFileRevision(at: file) == revision else { return }
            hit.rows.removeAll()
            hit.revision = revision
            hit.stats = read.stats
            for (index, message) in read.messages.enumerated() {
                if let id = message.savedMessageID, hit.wanted.contains(id), hit.rows[id] == nil { hit.rows[id] = (index, message) }
            }
            let saved = hit
            page.withLock { if $0[file]?.wanted == saved.wanted { $0[file] = saved } }
        }

        func message(_ id: String, session: String, file: URL, reader: SessionHistoryReader)
            -> (index: Int, message: HistoryChatMessage, stats: SessionHistoryReadStats)? {
            guard let hit = page.withLock({ $0[file] }), let stats = hit.stats, let row = hit.rows[id], row.message.session == session, !row.message.row.isOver,
                  let safeID = NativeAgentChatSessionID.normalizedPathComponent(session),
                  let path = try? reader.transcriptPath(for: safeID, transcriptURL: file),
                  unsafe access(path.path, R_OK) == 0, ContactThread.regularFileRevision(at: path) == hit.revision else { return nil }
            return (row.index, row.message, stats)
        }
    }
}
