import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+ChatHistoryMoment.swift` | Open one settled moment whole: every saved row of its exchange, words and receipts in order, a page at a time and how many lines of the conversation do not read, from the live conversation or its archive, with who it came from as its line had it |

extension ToolDispatcher {
    func chatMoment(run: String, input: ReadChatMessageArgs, turn: Turn) async throws -> JSONValue {
        let supplied = input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let session: String
        if turn.untrustedSteering {
            session = try chatHistoryServingSession(turn)
            guard supplied.isEmpty || supplied == session else { throw Self.chatHistoryPrivacyRefusal }
        } else {
            session = supplied.isEmpty ? try chatHistoryServingSession(turn) : try validatedChatSessionId(supplied)
        }
        var unread = 0
        let archive = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: session, archived: archive.files)
        let reader = SessionHistoryReader(dataRoot: dataRoot)
        var rows: [HistoryChatMessage] = []
        for (_, file) in files where rows.isEmpty {
            let read = try await reader.messagesWithStats(forSessionId: session, transcriptURL: file)
            if read.stats.mode == "missing" { continue }
            let exchanges = ExchangeRuns(read.messages), exchange = exchanges.of(run, in: session), lines = read.stats.malformedRowCount + read.stats.invalidShapeRowCount
            rows = read.messages.filter { exchanges.exchange($0) == exchange }
            unread = rows.isEmpty ? unread + lines : lines
        }
        guard let first = rows.first else {
            if turn.untrustedSteering, try chatHistoryServingSession(turn) != session { throw Self.chatHistoryPrivacyRefusal }
            let unavailable = archive.unavailableSessionIDs.contains(session)
            let complete = !unavailable && unread == 0
            let reason = unavailable ? "I couldn't read the archive to check for that moment."
                : unread > 0 ? "I couldn't read every line, so I may have missed that moment."
                : "I found no such moment here."
            return .object(["status": .string(complete ? "not_found" : "error"), "message_id": .string(input.messageID),
                            "session_id": .string(session), "unreadable_lines": .int(Int64(unread)),
                            "coverage": .object(["complete": .bool(complete)]), "reason": .string(reason)])
        }
        let others = MomentProvenance(rows).others(than: TurnRunner.telegramOwnerId(dataRoot: dataRoot)).sorted()
        var parts: [String] = [], peers: [String] = [], whose: [String] = []
        let names = SessionHistoryPromptRenderer.names(for: rows, dataRoot: dataRoot)
        for row in rows {
            let fields = try row.opened(), metadata = JSONValue.objectOrEmpty(fields["metadata"])
            let role = row.replayShape.role
            let words = row.replayShape.isTool ? ChatHistorySearchRow.persistedToolReceiptText(row: fields, metadata: metadata)
                : try SessionHistoryPromptRenderer.renderable(row, names: names)?.displayContent ?? ""
            guard !words.isEmpty else { continue }
            let stamp = row.recordedDate.map { SessionHistoryPromptRenderer.stamp($0) + " " } ?? ""
            var label = role
            if role == "user", let receipt = ExchangeLineage.Receipt(metadata), receipt.run != SessionStrand.run(row) {
                label += receipt.confirmed.map { " added, received " + $0 } ?? " added, arrival time only"
            }
            parts.append(stamp + "[" + label + "] " + words)
            if let peer = ChatHistorySearchRow.persistedHistoryPeer(role: row.role, row: fields) { peers += peer.components(separatedBy: "\n") }
            for words in ChatHistorySearchRow.persistedHistoryWords(role: row.role, row: fields) where !whose.contains(words) { whose.append(words) }
        }
        if turn.untrustedSteering, try chatHistoryServingSession(turn) != session { throw Self.chatHistoryPrivacyRefusal }
        var moment = SavedMessage(messageID: input.messageID, sessionID: session, timestamp: first.timestamp,
            evidenceType: "settled_moment", receiptCoverage: Self.toolReceiptCoverage, rows: rows.count, unreadableLines: unread)
        let page = moment.page(parts.joined(separator: "\n\n"), input: input, reach: turn.reach)
        if unread > 0 {
            moment.unreadableNote = "\(unread) of this conversation's saved lines do not read, so a line of this moment may be missing here."
        }
        var seen: Set<String> = []
        let steering = (peers + others).filter { seen.insert($0).inserted }.joined(separator: "\n")
        moment.hear(Self.heardFrom(steering.isEmpty ? nil : steering, whose: whose, words: page, dataRoot: dataRoot))
        if MomentProvenance.words(of: Set(others), standBy: PeerTrust.read(others, dataRoot: dataRoot)),
           let title = try readChatHistorySessionMetadata()[session]?.title, !title.isEmpty { moment.sessionTitle = title }
        return try moment.answer(status: "ok")
    }
}
