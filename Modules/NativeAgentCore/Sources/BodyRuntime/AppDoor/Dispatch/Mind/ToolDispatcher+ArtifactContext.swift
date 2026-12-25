import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
// Blueprint: | `ToolDispatcher+ArtifactContext.swift` | Assemble an artifact search reply |

extension ToolDispatcher {
    func impl_artifact_find(turn: Turn, invocation: ChatToolInvocation, input: ArtifactFindArgs, surface: String) async throws -> JSONValue {
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count <= 500 else {
            throw AutonomyGateError.toolDenied(reason: "artifact_find needs a description between 1 and 500 characters.")
        }
        let requestedSession = input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let restricted = turn.untrustedSteering
        let own = restricted ? try chatHistoryServingSession(turn) : nil
        let session: String?
        if let requestedSession, !requestedSession.isEmpty {
            guard let safe = NativeAgentChatSessionID.normalizedPathComponent(requestedSession) else {
                throw AutonomyGateError.toolDenied(reason: "artifact_find: invalid session_id")
            }
            if let own, own != safe { throw Self.chatHistoryPrivacyRefusal }
            session = safe
        } else { session = own }
        if input.current {
            return try await currentArtifacts(input, query: query, conversation: session, turn: turn, invocation: invocation, surface: surface)
        }
        let (candidates, coverage) = try await artifactRecords(input, query: query, session: session, turn: turn)
        let limit = turn.reach.ranked(input.limit, usual: 6, most: 12)
        let offset = max(0, input.sessionOffset ?? 0)
        if !restricted, turn.untrustedSteering { throw Self.chatHistoryPrivacyRefusal }
        let complete = coverage.completeInDeclaredScope
        let artifacts = candidates.dropFirst(min(offset, candidates.count)).prefix(limit).map(\.value)
        let next = min(offset, candidates.count) + artifacts.count
        let more = next < candidates.count
        let status = candidates.isEmpty ? (complete ? "not_found" : "incomplete") : "ok"
        return try ArtifactSearch(artifacts: artifacts, matchedRecordCount: candidates.count, moreMatchesInPage: more,
            nextSessionOffset: more ? next : nil,
            interpretation: "Historical references only. Verify current bytes, version, delivery and approval separately.",
            coverage: coverage).answer(status: status)
    }

    func artifactRecords(_ input: ArtifactFindArgs, query: String, session: String?, turn: Turn,
                         topic supplied: WorkContextQuery? = nil) async throws -> ([ArtifactContext.Candidate], ArtifactSearch.Coverage) {
        let offset = max(0, input.sessionOffset ?? 0)
        var listingFailed = false
        var archived: [String: [URL]] = [:]
        var failures: Set<String> = []
        do {
            let catalog = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
            archived = catalog.files
            failures = catalog.unavailableSessionIDs.filter { session == nil || session == $0 }
        }
        catch { listingFailed = true }
        let files: [(String, URL)]
        do {
            files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: session, archived: archived)
        } catch {
            files = []
            listingFailed = true
        }
        if session == nil {
            do {
                let sessions = try readChatHistorySessionMetadata()
                failures.formUnion(ChatHistorySessionMetadata.missingLive(sessions, files: files, archived: archived))
            } catch { listingFailed = true }
        }
        let picture = try ChatHistoryIndex.shared(dataRoot: dataRoot).picture(of: files.map(\.1))
        let topic = try supplied ?? WorkContextQuery.topics([query], dataRoot: dataRoot)[0]
        var malformed = 0
        var candidates: [ArtifactContext.Candidate] = []
        var seenMessages: Set<String> = []
        for (sessionID, file) in files {
            try Task.checkCancellation()
            guard picture.read[file] != nil else { failures.insert(sessionID); continue }
            do {
                candidates += try ArtifactContext.chatCandidates(picture, file: file, sessionID: sessionID, query: query, topic: topic,
                    dataRoot: dataRoot, turn: turn, current: input.current, seenMessages: &seenMessages, malformed: &malformed)
            } catch {
                try Task.checkCancellation()
                failures.insert(sessionID)
            }
        }
        var deskAvailable = true
        if session == nil {
            do {
                let state = try await DeskStore(dataRoot: dataRoot).liveState()
                candidates += ArtifactContext.deskCandidates(state.items, query: query, topic: topic, dataRoot: dataRoot, turn: turn)
            } catch { deskAvailable = false }
        }
        if !input.current {
            candidates.sort {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
                return $0.tie < $1.tie
            }
        }
        let complete = !listingFailed && failures.isEmpty && malformed == 0 && deskAvailable
        let coverage = ArtifactSearch.Coverage(completeInDeclaredScope: complete, scope: session == nil ? "chat_history_and_live_desk" : "explicit_chat_session",
            sessionsScanned: Set(files.map { $0.0 }).count, transcriptsScanned: files.count, sessionOffset: offset,
            unavailableSessions: failures.count, malformedRows: malformed, directoryListingFailed: listingFailed, deskAvailable: deskAvailable,
            note: "Live and archived exchanges plus live Desk when unscoped. session_offset counts ranked matches.")
        return (candidates, coverage)
    }
}
