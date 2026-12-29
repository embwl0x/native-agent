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
    static var chatHistoryPrivacyRefusal: AutonomyGateError {
        .toolDenied(reason: "This turn may read saved messages only from its own conversation while an untrusted peer steers it.")
    }

    func chatHistoryServingSession(_ turn: Turn) throws -> String {
        guard let session = NativeAgentChatSessionID.normalizedPathComponent(ChatToolSessionInjection.currentSession(turn: turn)) else {
            throw Self.chatHistoryPrivacyRefusal
        }
        return session
    }

    private static func nearestConversations(dataRoot: URL, turn: Turn) throws -> [String: Int] {
        guard let own = ChatToolSessionInjection.currentSession(turn: turn) else { return [:] }
        let near = [own] + (try SessionStrand.view(from: own, dataRoot: dataRoot, turn: turn)?.members.map(\.id) ?? [])
        return Dictionary(near.enumerated().map { ($0.element, $0.offset) }) { first, _ in first }
    }

    static func wordsAsSent(_ message: HistoryChatMessage) throws -> String {
        guard message.role.lowercased() == "user", message.row.hasAttachments,
              let metadata = try message.opened()["metadata"]?.objectValue,
              let sent = SentTurnContext(metadata: metadata)?.userText else { return message.content }
        return ChatSecretRedactor.redactText(sent)
    }

    func impl_read_chat_message(input: ReadChatMessageArgs, turn: Turn,
                                searchHits: SessionHistoryReader.SearchHits? = nil) async throws -> JSONValue {
        if let run = SettledMoment.run(inMessageID: input.messageID.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return try await chatMoment(run: run, input: input, turn: turn)
        }
        return try await chatMessage(input: input, turn: turn, searchHits: searchHits)
    }

    private func chatMessage(input: ReadChatMessageArgs, turn: Turn,
                             searchHits: SessionHistoryReader.SearchHits?) async throws -> JSONValue {
        let requestedID = input.messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedID.isEmpty else {
            throw AutonomyGateError.toolDenied(
                reason: "Give a message id or the turn id Desk shows."
            )
        }
        let suppliedSession = input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let restricted = turn.untrustedSteering
        let requestedSession: String?
        if restricted {
            let session = try chatHistoryServingSession(turn)
            if let suppliedSession, !suppliedSession.isEmpty, suppliedSession != session { throw Self.chatHistoryPrivacyRefusal }
            requestedSession = session
        } else { requestedSession = suppliedSession }

        var search = try messageSearch(requestedID, session: requestedSession, fromPlace: input.place != nil, turn: turn)
        let reader = SessionHistoryReader(dataRoot: dataRoot)
        let looks = try await locateMessage(in: &search)
        await search.read(looks, reader: reader, searchHits: searchHits)
        if !restricted, turn.untrustedSteering {
            let own = try chatHistoryServingSession(turn)
            guard search.found?.sessionId == own, search.alsoIn.isEmpty else { throw Self.chatHistoryPrivacyRefusal }
        }
        let coverage = search.coverage
        guard let found = search.found else {
            return .object([
                "status": .string(coverage.complete ? "not_found" : "error"),
                "message_id": .string(requestedID),
                "searched_session_count": .int(Int64(Set(search.files.map { $0.0 }).count)),
                "coverage": .object(try coverage.fields()),
                "reason": .string(!coverage.complete
                    ? """
                        History could not be read completely. This does not establish that the message is absent. Preserve the original locator; do \
                        not recreate or replay the original action.
                        """
                    : restricted ? "No message with that id in this conversation. Use chat.search or the heard turn id."
                    : input.place?.session != nil ? "The conversation this pointer names no longer holds that message."
                    : search.noSuchSession
                    ? "There is no conversation \(requestedSession ?? ""), and no message with that id in any transcript. Use chat.search or the heard turn id."
                    : requestedSession?.isEmpty == false
                    ? "No message with that id in that session. Drop session_id to search every transcript."
                    : "No message with that id in any transcript. Use chat.search or the heard turn id."),
            ])
        }

        return try messageAnswer(found, messageId: search.messageId, alsoIn: search.alsoIn, coverage: coverage, input: input, turn: turn)
    }

    private func messageSearch(_ id: String, session requestedSession: String?, fromPlace: Bool, turn: Turn) throws -> MessageSearch {
        var files: [(String, URL)]
        var listingFailed = false
        let archive = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
        let named = try requestedSession.flatMap { $0.isEmpty ? nil : $0 }.map(validatedChatSessionId)
        let noSuchSession = named.map {
            !fromPlace && !turn.untrustedSteering && !archive.sessionIDs.contains($0)
                && !FileManager.default.fileExists(atPath: DataRootPaths.liveTranscript($0, in: dataRoot).path)
        } ?? false
        let scopedSession = noSuchSession ? nil : named
        if let scopedSession {
            files = try ChatSessionRetention.transcriptFiles(
                dataRoot: dataRoot, sessionId: scopedSession, archived: archive.files)
        } else {
            do {
                files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: archive.files)
            } catch {
                files = []
                listingFailed = true
            }
        }

        if fromPlace, scopedSession == nil {
            let near = try Self.nearestConversations(dataRoot: dataRoot, turn: turn)
            files = files.enumerated().sorted {
                (near[$0.element.0] ?? .max, $0.offset) < (near[$1.element.0] ?? .max, $1.offset)
            }.map(\.element)
        }

        return MessageSearch(scopedSession: scopedSession, listingFailed: listingFailed, archive: archive, files: files, messageId: id,
                             missingSessions: archive.unavailableSessionIDs.filter { scopedSession == nil || $0 == scopedSession },
                             noSuchSession: noSuchSession)
    }

    private func locateMessage(in search: inout MessageSearch) async throws -> [URL: HistorySnapshot.Look] {
        let picture = try ChatHistoryIndex.shared(dataRoot: dataRoot).snapshot(of: search.files.map(\.1))
        var looks = try picture.looks(for: search.messageId)
        if !looks.values.contains(where: \.holdsMessage) {
            let named = try await ChatHistoryIndex.shared(dataRoot: dataRoot).messageTurn(.init(search.messageId, session: search.scopedSession))
            if named.issue == "ambiguous" {
                throw ToolFailureError("More than one message matches. Give its full id and session_id.",
                    argumentPath: "message_id", effects: .none, code: "ambiguous_message")
            }
            if named.issue == nil || named.issue == "turn unknown", let room = named.session {
                search.messageId = named.message
                search.files.removeAll { $0.0 != room }
                looks = try picture.looks(for: search.messageId)
            }
        }
        return looks
    }

    private struct MessageSearch {
        let scopedSession: String?
        let listingFailed: Bool
        let archive: ChatSessionRetention.ArchiveTranscriptCatalog
        var files: [(String, URL)]
        var messageId: String
        typealias Match = (sessionId: String, index: Int, message: HistoryChatMessage, stats: SessionHistoryReadStats)
        var found: Match?
        var alsoIn: [String] = []
        var unreadableSessionCount = 0
        var missingSessions: Set<String>
        let noSuchSession: Bool
        var malformedRowCount = 0
        var invalidShapeRowCount = 0

        private mutating func countDamage(_ stats: SessionHistoryReadStats) {
            malformedRowCount += stats.malformedRowCount
            invalidShapeRowCount += stats.invalidShapeRowCount
        }

        private mutating func accept(_ session: String, _ index: Int, _ message: HistoryChatMessage, _ stats: SessionHistoryReadStats) {
            if found == nil {
                found = (session, index, message, stats)
            } else if found?.sessionId != session, !alsoIn.contains(session) {
                alsoIn.append(session)
            }
        }

        var coverage: HistoryCoverage {
            let complete = !listingFailed && unreadableSessionCount == 0
                && missingSessions.isEmpty && malformedRowCount == 0 && invalidShapeRowCount == 0
            return HistoryCoverage(complete: complete, scope: scopedSession != nil ? "explicit_session" : "all_sessions",
                directoryListingFailed: listingFailed, unreadableSessionCount: unreadableSessionCount, missingSessionCount: missingSessions.count,
                malformedRowCount: malformedRowCount, invalidShapeRowCount: invalidShapeRowCount)
        }

        mutating func read(_ looks: [URL: HistorySnapshot.Look], reader: SessionHistoryReader, searchHits: SessionHistoryReader.SearchHits?) async {
            for (sessionId, file) in files {
                if let hit = searchHits?.message(messageId, session: sessionId, file: file, reader: reader) {
                    countDamage(hit.stats)
                    accept(sessionId, hit.index, hit.message, hit.stats)
                    continue
                }
                guard let look = looks[file] else {
                    if FileManager.default.fileExists(atPath: file.path) { unreadableSessionCount += 1 }
                    else if scopedSession == nil || archive.files[sessionId]?.contains(file) == true { missingSessions.insert(sessionId) }
                    continue
                }
                guard look.holdsMessage else {
                    malformedRowCount += look.malformed
                    invalidShapeRowCount += look.misshapen
                    continue
                }
                let revision = searchHits == nil ? nil : ContactThread.regularFileRevision(at: file)
                guard let read = try? await reader.messagesWithStats(forSessionId: sessionId, transcriptURL: file) else {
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
                countDamage(read.stats)
                searchHits?.keep(read, at: file, revision: revision)
                let messages = read.messages
                guard let index = messages.firstIndex(where: { $0.savedMessageID == messageId }) else { continue }
                accept(sessionId, index, messages[index], read.stats)
            }
        }
    }

    private func messageAnswer(_ found: MessageSearch.Match, messageId: String, alsoIn: [String], coverage: HistoryCoverage,
                               input: ReadChatMessageArgs, turn: Turn) throws -> JSONValue {
        let isToolReceipt = found.message.role.lowercased() == "tool"
        let row = try found.message.extras?.objectValue
        let readText: String
        if isToolReceipt, let row {
            readText = ChatHistorySearchRow.persistedToolReceiptText(row: row, metadata: JSONValue.objectOrEmpty(row["metadata"]))
        } else {
            readText = input.place == nil ? found.message.content : try Self.wordsAsSent(found.message)
        }
        var message = SavedMessage(messageID: messageId, sessionID: found.sessionId, role: found.message.role, timestamp: found.message.timestamp,
            messageIndex: found.index, coverage: coverage)
        let page = message.page(readText, input: input, reach: turn.reach)
        if let row {
            lazy var names = ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot)
            let metadata = JSONValue.objectOrEmpty(row["metadata"])
            if found.message.role.lowercased() == "user",
               let label = ChatTranscriptEvidenceRendering.recordedOriginLabel(row, role: "user", names: names),
               let origin = metadata["origin"] {
                (message.origin, message.authorship) = (origin, label)
            }
            if let attribution = MessageAttribution.recorded(in: metadata) {
                message.attribution = try ChatTranscriptEvidenceRendering.shownAttribution(attribution, names: names)
            }
            if found.message.role.lowercased() == "user" {
                message.pointedAt = InHand.recorded(in: metadata)?.told
                message.heardTo = HeardTo.recorded(in: metadata)?.told
            }
            if found.message.role.lowercased() == "assistant" {
                message.base(on: ConversationReader.basis(row["metadata"]?.objectValue, dataRoot: dataRoot))
            }
            message.hear(Self.heardFrom(ChatHistorySearchRow.persistedHistoryPeer(role: found.message.role, row: row),
                                        whose: ChatHistorySearchRow.persistedHistoryWords(role: found.message.role, row: row), words: page, dataRoot: dataRoot))
        }
        if found.stats.malformedRowCount > 0 || found.stats.invalidShapeRowCount > 0 {
            message.messageIndex = nil
            message.messageIndexNote = """
                Source row index unavailable because earlier rows may have been skipped. Use the exact message_id and session_id.
                """
        }
        if !coverage.complete {
            message.coverageNote = """
                The returned message was readable, but other history evidence was unavailable or malformed. Other copies or missing messages cannot \
                be ruled out.
                """
        }
        if isToolReceipt { (message.evidenceType, message.receiptCoverage) = ("persisted_tool_receipt", Self.toolReceiptCoverage) }
        if !alsoIn.isEmpty {
            (message.alsoInSessions, message.sessionAmbiguous) = (alsoIn, true)
            message.note = "This id also exists in \(alsoIn.count) other session(s) — forks copy rows verbatim. "
                + "Returned the copy in session_id '\(found.sessionId)'. "
                + "Pass session_id to read a named copy."
        }
        if let title = try readChatHistorySessionMetadata()[found.sessionId]?.title, !title.isEmpty { message.sessionTitle = title }
        return try message.answer(status: "ok")
    }
}
