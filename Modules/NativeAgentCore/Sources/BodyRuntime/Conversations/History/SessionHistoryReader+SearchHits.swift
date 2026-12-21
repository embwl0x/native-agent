import Foundation
import Darwin
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `SessionHistoryReader+SearchHits.swift` | Reuse exact hits from one script's search page while the authorized transcript revision holds |

extension SessionHistoryReader {
    final class SearchHits: ToolInvocationPart, Sendable {
        static let unset: SearchHits? = nil

        struct File: Sendable {
            let session: String
            let revision: SnapshotTailOpLog.FileStamp
            let stats: SessionHistoryReadStats
            let rows: [String: (index: Int, message: HistoryChatMessage)]
        }

        private let page = Mutex<[String: File]>([:])

        func replace(with hits: [String: File]) {
            page.withLock { $0 = hits }
        }

        func message(_ id: String, session: String, file: URL, reader: SessionHistoryReader)
            -> (index: Int, message: HistoryChatMessage, stats: SessionHistoryReadStats)? {
            guard let hit = page.withLock({ $0[file.path] }), hit.session == session, let row = hit.rows[id],
                  let safeID = NativeAgentChatSessionID.normalizedPathComponent(session),
                  let path = try? reader.transcriptPath(for: safeID, transcriptURL: file),
                  access(path.path, R_OK) == 0, ContactThread.regularFileRevision(at: path) == hit.revision else { return nil }
            return (row.index, row.message, hit.stats)
        }
    }
}
