import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
import Synchronization
// Blueprint: | `HumanConversationIndex.swift` | bounded human index; unavailable source/revision never invents provenance |

package enum HumanConversationIndex {
    private static let cachedRows = Mutex<[String: (stamp: SnapshotTailOpLog.FileStamp, rows: [[String: JSONValue]])]>([:])

    package static func rows(dataRoot: URL) throws -> [[String: JSONValue]] {
        let path = dataRoot.appendingPathComponent("chat/sessions.json")
        let key = dataRoot.standardizedFileURL.path
        let snapshot = try ChatSessionIndexFile.snapshot(at: path)
        if snapshot.stamp == .absent {
            cachedRows.withLock { $0.removeValue(forKey: key) }
            return []
        }
        if let presentStamp = snapshot.stamp, case .present = presentStamp,
           let hit = cachedRows.withLock({ $0[key] }), hit.stamp == presentStamp {
            return hit.rows
        }
        let filtered = snapshot.rows
            .filter { row in
                guard let source = row["source"]?.stringValue else { return false }
                return MyQueue.Door.allCases.contains { ChatThreadKind.transcriptSource(surface: $0.rawValue) == source }
                    && row["archived"] != .bool(true)
                    && row["id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }).flatMap(NativeAgentChatSessionID.normalizedPathComponent) != nil
            }
            .sorted { ($0["updatedAt"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) ?? "") > ($1["updatedAt"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0
                }) ?? "") }
        if let presentStamp = snapshot.stamp, case .present = presentStamp {
            cachedRows.withLock { entries in
                if entries.count >= 8 && entries[key] == nil, let evicted = entries.keys.first {
                    entries.removeValue(forKey: evicted)
                }
                entries[key] = (presentStamp, filtered)
            }
        }
        return filtered
    }

    package static func list(_ input: [String: JSONValue], dataRoot: URL) throws -> JSONValue {
        let limit = min(16, max(1, input["limit"]?.strictInt ?? 8))
        let rows = try rows(dataRoot: dataRoot)
        let offset = min(rows.count, max(0, input["offset"]?.strictInt ?? 0))
        let selected = rows.dropFirst(offset).prefix(limit)
        let conversations = selected.map { row -> JSONValue in
            .object(["conversation_session_id": row["id"] ?? .null, "title": row["title"] ?? .string("Conversation"),
                "surface": row["source"]?.stringValue.map { JSONValue.string(ChatThreadKind.surface(transcriptSource: $0)) } ?? .null,
                "updated_at": row["updatedAt"] ?? .null,
                "revision": ChatSessionIndexFile.transcriptGeneration(in: row).map { .string(String($0)) } ?? .null,
                "source_revision": ChatSessionIndexFile.transcriptGeneration(in: row).map { .string(String($0)) } ?? .null,
                "preview": .string(String((shownPreview(row) ?? "").prefix(400)))])
        }
        let next = offset + selected.count
        return .object(["status": .string("ok"), "conversations": .array(conversations),
            "offset": .int(Int64(offset)), "has_more": .bool(next < rows.count),
            "next_offset": next < rows.count ? .int(Int64(next)) : .null,
            "note": .string("Open a conversation to read its current messages and available reply action.")])
    }

    package static func previewStamp(_ row: [String: JSONValue]) -> TranscriptRowStamp? {
        TranscriptRowStamp(json: row[TranscriptRowStamp.previewKey])
    }

    package static func shownPreview(_ row: [String: JSONValue]) -> String? {
        guard let text = row["lastMessagePreview"]?.stringValue, !text.isEmpty, previewStamp(row) != nil else { return nil }
        let prose = ToolCallParser.stripProtocolDebris(text)
        return prose.allSatisfy(\.isWhitespace) ? nil : prose
    }

}
