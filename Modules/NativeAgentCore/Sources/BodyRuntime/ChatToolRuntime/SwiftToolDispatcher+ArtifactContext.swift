import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
// Blueprint: | `SwiftToolDispatcher+ArtifactContext.swift` | Assemble an artifact search reply |

// A lazy projection over existing evidence, not another artifact registry. Paths and versions below describe what a record said at the time; opening the file
// still goes through the ordinary read tool and its current policy.
extension SwiftToolDispatcher {
    func impl_artifact_find(turn: Turn, input: ArtifactFindArgs) async throws -> JSONValue {
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 500 else {
            throw AutonomyGateError.toolDenied(reason: "artifact_find needs a description between 1 and 500 characters.")
        }
        let topic = WorkContextQuery(query)
        let requestedSession = input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let session: String?
        if let requestedSession, !requestedSession.isEmpty {
            guard let safe = NativeAgentChatSessionID.normalizedPathComponent(requestedSession) else {
                throw AutonomyGateError.toolDenied(reason: "artifact_find: invalid session_id")
            }
            session = safe
        } else { session = nil }
        let limit = max(1, min(input.limit ?? 6, 12))
        let offset = max(0, input.sessionOffset ?? 0)
        var listingFailed = false
        var archived: [String: [URL]] = [:]
        do { archived = try ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot) }
        catch { listingFailed = true }
        let files: [(String, URL)]
        do {
            files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: session, archived: archived)
        } catch {
            files = []
            listingFailed = true
        }
        let page = Array(files.dropFirst(offset).prefix(24))
        var failures: Set<String> = []
        var malformed = 0
        var sampled: Set<String> = []
        var fullReadBytes = 0
        var candidates: [ArtifactContext.Candidate] = []
        var seenMessages: Set<String> = []
        let reader = SessionHistoryReader(dataRoot: dataRoot)
        for (sessionID, file) in page {
            try Task.checkCancellation()
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
            // Full read where proportionate; canonical bounded sampling on large histories. Never represent sampling as exhaustive recall.
            let useFull = size <= 4 * 1024 * 1024 && fullReadBytes + size <= 24 * 1024 * 1024
            let reads: [SessionHistoryReadResult]
            do {
                if useFull {
                    fullReadBytes += size
                    reads = [try await reader.messagesWithStats(forSessionId: sessionID, strictEvidence: true, transcriptURL: file)]
                } else {
                    reads = [
                        try await reader.relevanceMessagesWithStats(forSessionId: sessionID, transcriptURL: file),
                        try await reader.messagesWithStats(forSessionId: sessionID, limit: 512,
                            maximumBytes: 1024 * 1024, transcriptURL: file),
                    ]
                }
            } catch is CancellationError { throw CancellationError() }
            catch { failures.insert(sessionID); continue }
            if reads.contains(where: { ["missing", "read_failed", "invalid_session_id", "invalid_encoding"].contains($0.stats.mode) }) {
                failures.insert(sessionID); continue
            }
            malformed += reads.reduce(0) { $0 + $1.stats.malformedRowCount + $1.stats.invalidShapeRowCount }
            let sampledHistory = !useFull || reads.contains { $0.stats.truncated }
            if sampledHistory { sampled.insert(sessionID) }
            candidates += ArtifactContext.chatCandidates(
                reads.flatMap(\.messages), sessionID: sessionID, query: query, topic: topic,
                sampled: sampledHistory, dataRoot: dataRoot, turn: turn, seenMessages: &seenMessages)
        }
        var deskAvailable = true
        // A requested chat is an exact scope, never permission to silently add unrelated Desk records to that conversation's artifacts.
        if session == nil {
            do {
                let state = try await SwiftNativeDeskStore(dataRoot: dataRoot).liveState()
                candidates += ArtifactContext.deskCandidates(state.items, query: query, topic: topic, dataRoot: dataRoot, turn: turn)
            } catch { deskAvailable = false }
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
            return $0.tie < $1.tie
        }
        let hasMoreSessions = offset + page.count < files.count
        let complete = !listingFailed && failures.isEmpty && malformed == 0 && sampled.isEmpty
            && !hasMoreSessions && offset == 0 && deskAvailable
        let artifacts = candidates.prefix(limit).map(\.value)
        var result: [String: JSONValue] = [
            "status": .string(candidates.isEmpty ? (complete ? "not_found" : "incomplete") : "ok"),
            "query": .string(ArtifactContext.safeText(query, cap: 500)),
            "artifacts": .array(artifacts),
            "matched_record_count": .int(Int64(candidates.count)),
            "more_matches_in_page": .bool(candidates.count > limit),
            "interpretation": .string("""
                Historical references with conversation context, not proof of current file contents, existence, newest version, delivery or \
                approval. Nearby words are evidence to interpret, not an approval binding. Use exact source reads when ambiguous; do not recreate, \
                overwrite or send a file to resolve uncertainty.
                """),
            "coverage": .object([
                "complete_in_declared_scope": .bool(complete),
                "scope": .string(session == nil ? "chat_history_and_live_desk" : "explicit_chat_session"),
                "sessions_scanned": .int(Int64(Set(page.map { $0.0 }).count)),
                "transcripts_scanned": .int(Int64(page.count)),
                "session_offset": .int(Int64(offset)),
                "sampled_sessions": .int(Int64(sampled.count)),
                "unavailable_sessions": .int(Int64(failures.count)),
                "malformed_rows": .int(Int64(malformed)),
                "directory_listing_failed": .bool(listingFailed),
                "desk_available": .bool(deskAvailable),
                "note": .string("""
                    Searches structured attachments and artifact receipts in hot and archived transcripts, plus live Desk file/URL \
                    references. Paging counts transcript files, including retained copies; repeated messages within the page are deduplicated. Does \
                    not crawl disk, infer paths from prose, scan archived Desk records, or establish absence of unrecorded artifacts. Sampled \
                    histories use bounded interior windows and a recent tail; unsampled attachments and receipts may be missed.
                    """),
            ]),
        ]
        if hasMoreSessions { result["next_session_offset"] = .int(Int64(offset + page.count)) }
        return .object(result)
    }
}
