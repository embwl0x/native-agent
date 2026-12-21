import MindCore
import DeskCore
import Foundation
import NativeAgentShared
import SenseCore
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MacNerves
// Blueprint: | `ToolDispatcher+ChatHistoryMessage.swift` | Keep selected-transcript gaps explicit. |

extension ToolDispatcher {
    static let readChatMessageDefaultPageCharacters = 8_000
    static let readChatMessageMaximumPageCharacters = 16_000

    static var chatHistoryPrivacyRefusal: AutonomyGateError {
        .toolDenied(reason: "This turn may read saved messages only from its own conversation while an untrusted peer steers it.")
    }

    func chatHistoryServingSession(_ turn: Turn) throws -> String {
        guard let session = NativeAgentChatSessionID.normalizedPathComponent(ChatToolSessionInjection.currentSession(turn: turn)) else {
            throw Self.chatHistoryPrivacyRefusal
        }
        return session
    }

    func impl_read_chat_message(input: ReadChatMessageArgs, invokedAs: String, turn: Turn,
                                searchHits: SessionHistoryReader.SearchHits? = nil) async throws -> JSONValue {
        let messageId = input.messageID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !messageId.isEmpty else {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher: app action chat.message needs the message_id that app action chat.search returned"
            )
        }
        let offset = max(0, input.offset ?? 0)
        let limit = max(
            1,
            min(
                input.limit ?? Self.readChatMessageDefaultPageCharacters,
                Self.readChatMessageMaximumPageCharacters
            )
        )
        let suppliedSession = input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let restricted = turn.untrustedSteering
        let requestedSession: String?
        if restricted {
            let session = try chatHistoryServingSession(turn)
            if let suppliedSession, !suppliedSession.isEmpty, suppliedSession != session { throw Self.chatHistoryPrivacyRefusal }
            requestedSession = session
        } else { requestedSession = suppliedSession }

        let files: [(String, URL)]
        var listingFailed = false
        let archive = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
        let scopedSession: String?
        if let requestedSession, !requestedSession.isEmpty {
            let session = try validatedChatSessionId(requestedSession)
            scopedSession = session
            files = try ChatSessionRetention.transcriptFiles(
                dataRoot: dataRoot, sessionId: session, archived: archive.files)
        } else {
            scopedSession = nil
            do {
                files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: archive.files)
            } catch {
                files = []
                listingFailed = true
            }
        }

        let reader = SessionHistoryReader(dataRoot: dataRoot)
        var found: (sessionId: String, index: Int, message: HistoryChatMessage, stats: SessionHistoryReadStats)?
        var alsoIn: [String] = []
        var unreadableSessionCount = 0
        var missingSessions = archive.unavailableSessionIDs.filter { scopedSession == nil || $0 == scopedSession }
        var noSuchSession = false
        var malformedRowCount = 0
        var invalidShapeRowCount = 0
        func accept(_ session: String, _ index: Int, _ message: HistoryChatMessage, _ stats: SessionHistoryReadStats) {
            if found == nil {
                found = (session, index, message, stats)
            } else if found?.sessionId != session, !alsoIn.contains(session) {
                alsoIn.append(session)
            }
        }
        let index = ChatHistoryIndex.shared(dataRoot: dataRoot)
        for (sessionId, file) in files {
            if let hit = searchHits?.message(messageId, session: sessionId, file: file, reader: reader) {
                accept(sessionId, hit.index, hit.message, hit.stats)
                continue
            }
            guard let rows = try? index.rows(at: file, receipts: false) else {
                if FileManager.default.fileExists(atPath: file.path) { unreadableSessionCount += 1 }
                else if scopedSession == nil || archive.files[sessionId]?.contains(file) == true { missingSessions.insert(sessionId) }
                else if !archive.sessionIDs.contains(sessionId) { noSuchSession = true }
                continue
            }
            guard rows.contains(where: { $0.valid && $0.messageId == messageId }) else {
                malformedRowCount += rows.filter { $0.shape == 0 && !$0.identity.isEmpty }.count
                invalidShapeRowCount += rows.filter { $0.shape == 1 }.count
                continue
            }
            guard let read = try? await reader.messagesWithStats(forSessionId: sessionId, strictEvidence: true, transcriptURL: file) else {
                unreadableSessionCount += 1
                continue
            }
            if read.stats.mode == "missing" {
                missingSessions.insert(sessionId)
                continue
            }
            guard read.stats.mode == "full", !read.stats.truncated else {
                unreadableSessionCount += 1
                continue
            }
            malformedRowCount += read.stats.malformedRowCount
            invalidShapeRowCount += read.stats.invalidShapeRowCount
            let messages = read.messages
            guard let index = messages.firstIndex(where: { $0.savedMessageID == messageId }) else { continue }
            accept(sessionId, index, messages[index], read.stats)
        }
        let complete = !listingFailed && unreadableSessionCount == 0
            && missingSessions.isEmpty && malformedRowCount == 0 && invalidShapeRowCount == 0
        let coverage: JSONValue = .object([
            "complete": .bool(complete),
            "scope": .string(requestedSession?.isEmpty == false ? "explicit_session" : "all_sessions"),
            "directory_listing_failed": .bool(listingFailed),
            "unreadable_session_count": .int(Int64(unreadableSessionCount)),
            "missing_session_count": .int(Int64(missingSessions.count)),
            "malformed_row_count": .int(Int64(malformedRowCount)),
            "invalid_shape_row_count": .int(Int64(invalidShapeRowCount)),
        ])
        guard let found else {
            return .object([
                "status": .string(complete ? "not_found" : "error"),
                "runtime": .string("swift-native"),
                "tool": .string(invokedAs),
                "message_id": .string(messageId),
                "searched_session_count": .int(Int64(Set(files.map { $0.0 }).count)),
                "coverage": coverage,
                "reason": .string(!complete
                    ? """
                        History could not be read completely. This does not establish that the message is absent. Preserve the original locator; do \
                        not recreate or replay the original action.
                        """
                    : restricted ? "No message with that id in this conversation. Ids come from app action chat.search hits."
                    : noSuchSession
                    ? "There is no conversation \(requestedSession ?? ""). Drop session_id to search every transcript, or find it with chat.list."
                    : requestedSession?.isEmpty == false
                    ? "No message with that id in that session. Drop session_id to search every transcript."
                    : "No message with that id in any transcript. Ids come from app action chat.search hits."),
            ])
        }

        let isToolReceipt = found.message.role.lowercased() == "tool"
        let readText: String
        if isToolReceipt, case .object(let row)? = found.message.extras {
            readText = Self.persistedToolReceiptText(row: row, metadata: JSONValue.objectOrEmpty(row["metadata"]))
        } else {
            readText = found.message.content
        }
        let characters = Array(readText)
        let start = min(offset, characters.count)
        let end = min(start + limit, characters.count)
        let page = String(characters[start..<end])
        var response: [String: JSONValue] = [
            "status": .string("ok"),
            "runtime": .string("swift-native"),
            "tool": .string(invokedAs),
            "source": .string("chat_history_jsonl"),
            "message_id": .string(messageId),
            "session_id": .string(found.sessionId),
            "role": .string(found.message.role),
            "timestamp": .string(found.message.timestamp),
            "message_index": .int(Int64(found.index)),
            "coverage": coverage,
            "total_characters": .int(Int64(characters.count)),
            "offset": .int(Int64(start)),
            "returned_characters": .int(Int64(end - start)),
            "has_more": .bool(end < characters.count),
            "text": .string(page),
        ]
        if case .object(let row)? = found.message.extras {
            lazy var names = ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot)
            let metadata = JSONValue.objectOrEmpty(row["metadata"])
            if found.message.role.lowercased() == "user",
               let label = ChatTranscriptEvidenceRendering.recordedOriginLabel(row, role: "user", names: names),
               let origin = metadata["origin"] {
                response["origin"] = origin
                response["authorship"] = .string(label)
            }
            if let attribution = MessageAttribution.recorded(in: metadata) {
                response["attribution"] = try JSONValue.fromEncodable(attribution)
                ChatTranscriptEvidenceRendering.resolveAttributionNames(in: &response, names: names)
            }
            if found.message.role.lowercased() == "assistant" {
                response["based_on"] = ConversationReader.basedOn(row["metadata"]?.objectValue, dataRoot: dataRoot)
            }
            response.merge(Self.historyEvidence(Self.persistedHistoryPeer(role: found.message.role, row: row),
                                                words: page, dataRoot: dataRoot)) { _, new in new }
        }
        if found.stats.malformedRowCount > 0 || found.stats.invalidShapeRowCount > 0 {
            response["message_index"] = .null
            response["message_index_note"] = .string("""
                Source row index unavailable because earlier rows may have been skipped. Use the exact message_id and session_id.
                """)
        }
        if !complete {
            response["coverage_note"] = .string("""
                The returned message was readable, but other history evidence was unavailable or malformed. Other copies or missing messages cannot \
                be ruled out.
                """)
        }
        if isToolReceipt {
            response["evidence_type"] = .string("persisted_tool_receipt")
            response["receipt_coverage"] = .string(Self.toolReceiptCoverage)
        }
        if end < characters.count {
            response["next_offset"] = .int(Int64(end))
        }
        if !alsoIn.isEmpty {
            response["also_in_sessions"] = .array(alsoIn.map { .string($0) })
            response["session_ambiguous"] = .bool(true)
            response["note"] = .string(
                "This id also exists in \(alsoIn.count) other session(s) — forks copy rows verbatim. "
                + "Returned the most recently written copy, from session_id '\(found.sessionId)'. "
                + "Pass session_id to read a named copy."
            )
        }
        if let title = try readChatHistorySessionMetadata()[found.sessionId]?.title, !title.isEmpty {
            response["session_title"] = .string(title)
        }
        return .object(response)
    }
}
