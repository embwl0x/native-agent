import Foundation
import MindCore
import CryptoKit
import NativeAgentCore
import NativeAgentShared
import os
import Synchronization
import PersistenceCore
import SenseCore
import ProviderRouting
import MacNerves
// Blueprint: | `SessionHistoryPromptRenderer.swift` | Share each row's shape across lineage and replay, resolve contact names at reading, render earlier leads and recall the user's last exchange outside the mind stream. Whole-input-cache routes also send the live user row in replay form |

public enum SessionHistoryPromptRenderer {
    static let recallQueryCharCap = 1_200
    private static let normalizationInputCharacterCap = 8_000

    fileprivate final class SearchDocument: Sendable {
        typealias Counts = (length: Int, frequencies: [String: Int])
        private let cached = Mutex<Counts?>(nil)

        func counts(for content: String) -> Counts {
            cached.withLock { saved in
                if let saved { return saved }
                let tokens = SessionHistoryPromptRenderer.searchTokens(content)
                let counts: Counts = (tokens.count, tokens.reduce(into: [:]) { $0[$1, default: 0] += 1 })
                saved = counts
                return counts
            }
        }
    }

    package struct Renderable: Sendable {
        let role: String
        let content: String
        let historyIdentity: String
        let originLabel: String?
        let incompleteReplyLabel: String?
        let timestamp: String
        let stamp: String?
        let messageID: String
        package let isTool: Bool
        let isInlineCardPlaceholder: Bool
        package var runId: String? = nil
        package var sentContext: SentTurnContext? = nil
        var attachments: JSONValue? = nil
        var opensOwnThought = false
        var conversation: String? = nil
        var speaker: String { opensOwnThought ? "thought" : role }
        var isUsers: Bool { role == "user" && !opensOwnThought }
        fileprivate(set) var replayed = ""
        fileprivate let search = SearchDocument()

        var boundaryRunID: String? {
            isInlineCardPlaceholder ? nil : runId
        }

        var displayContent: String {
            ChatTranscriptEvidenceRendering.displayContent(
                content, originLabel: originLabel, incompleteReplyLabel: incompleteReplyLabel)
        }

        mutating func replay(words exact: String?) {
            let body = exact.map {
                ChatTranscriptEvidenceRendering.contentIncludingAttachments(
                    ChatSecretRedactor.redactText($0), attachments: attachments, wordsCarryAttachmentText: true)
            } ?? content
            let spoken = originLabel.flatMap { body.hasPrefix("[origin: \($0)]") ? nil : $0 }
            replayed = ChatTranscriptEvidenceRendering.displayContent(
                body, originLabel: spoken, incompleteReplyLabel: incompleteReplyLabel)
        }

        var replayedUserText: String {
            stamp.map { $0 + "\n" + replayed } ?? replayed
        }

        func replayedUserText(words exact: String) -> String {
            var row = self
            row.replay(words: exact)
            return row.replayedUserText
        }
    }

    package static func renderDetailed(
        renderables: [Renderable],
        deliveredHistoryIdentities: Set<String>,
        userMessage: String,
        sessionID: String,
        historyLimit: Int,
        budget: ContextBudgetPolicy.Resolved
    ) -> (text: String?, runs: Set<String>) {
        let cappedLimit = max(0, historyLimit)
        guard cappedLimit > 0 else { return (nil, []) }

        guard !renderables.isEmpty else { return (nil, []) }

        var sections: [String] = [
            "Earlier messages are history, not live readings; recheck anything current before relying on it."
        ]
        let leads = relevantEarlierSessionSnippets(
            userMessage: userMessage,
            sessionID: sessionID,
            promptRenderables: renderables,
            candidates: renderables,
            deliveredHistoryIdentities: deliveredHistoryIdentities,
            budget: budget
        )
        if let leads {
            sections.append(leads.text)
        }
        return (sections.joined(separator: "\n\n"), leads?.runs ?? [])
    }

    package static func recallQuery(
        userMessage: String,
        renderables: [Renderable],
        sessionID: String,
        cap maxCount: Int = recallQueryCharCap
    ) -> String {
        let currentUser = normalize(userMessage)
        let userAssistant = renderables.filter { $0.role == "user" || $0.role == "assistant" }

        guard !currentUser.isEmpty || !userAssistant.isEmpty else { return "" }

        let anchors = Array(userAssistant.prefix(3))
        let exchange = usersLastExchange(renderables, sessionID: sessionID)
        let latestUser = exchange?.asked
        let latestAssistant = exchange?.answered

        var lines: [String] = []
        if !currentUser.isEmpty {
            lines.append("Current user: \(cap(currentUser, 520))")
        }
        if let latestUser {
            lines.append("Latest prior user: \(cap(latestUser.content, 280))")
        }
        if let latestAssistant {
            lines.append("Latest assistant tail: \(cap(latestAssistant.content, 320))")
        }
        if !anchors.isEmpty {
            let rendered = anchors
                .map { "[\($0.speaker)] \(cap($0.content, 180))" }
                .joined(separator: " | ")
            lines.append("Initial anchors: \(rendered)")
        }

        return hardCap(lines.joined(separator: "\n"), maxCount)
    }

    package static func semanticRecallQuery(userMessage: String, recentTurns: [String]) -> String {
        guard ContextCorrectionScope.isReferentialFollowup(userMessage),
              !recentTurns.isEmpty else { return userMessage }
        let recent = recentTurns.suffix(2).map(boundedRecentWords).joined(separator: "\n")
        return String(userMessage.prefix(400)) + "\nRecent conversation:\n" + recent
    }

    private static func boundedRecentWords(_ text: String) -> String {
        text.count <= 600 ? text : String(text.prefix(398)) + "… " + String(text.suffix(200))
    }

    package static func renderable(_ message: HistoryChatMessage) -> Renderable? {
        message.renderedHistory { uncachedRenderable(message) }
    }

    package static func renderables(_ messages: [HistoryChatMessage], dataRoot: URL, cacheableOnly: Bool) async -> [Renderable] {
        var names: [String: String]?
        var rows: [Renderable] = []
        rows.reserveCapacity(messages.count)
        for message in messages {
            if cacheableOnly && Task.isCancelled { break }
            guard message.needsContactName else {
                if let row = renderable(message) { rows.append(row) }
                continue
            }
            if cacheableOnly { continue }
            if names == nil { names = ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot) }
            if let row = uncachedRenderable(message, names: names ?? [:]) { rows.append(row) }
        }
        return rows
    }

    struct Shape: Sendable {
        let role: String
        let isTool: Bool
        let isInlineCardPlaceholder: Bool
        let runID: String?
        let hasRun: Bool

        init(_ message: HistoryChatMessage) {
            let rawRole = message.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let fields = message.extras?.objectValue
            let metadata = fields?["metadata"]?.objectValue
            role = metadata?["mechanicalKind"] == .string(CognitiveMechanicalRowKind.systemRow.rawValue)
                ? "runtime" : (rawRole.isEmpty ? "message" : rawRole)
            isTool = role == "tool" || metadata?["kind"]?.stringValue?.lowercased() == "tool_use"
            isInlineCardPlaceholder = role == "tool" && ChatTranscriptEvidenceRendering.isInlineCardPlaceholder(metadata)
            runID = fields?["runId"]?.stringValue ?? metadata?["runId"]?.stringValue
            hasRun = runID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    package static func shape(_ message: HistoryChatMessage) -> (role: String, isTool: Bool, run: String?) {
        let shape = message.replayShape
        return (shape.role, shape.isTool, shape.isInlineCardPlaceholder ? nil : shape.runID)
    }

    private static func door(_ metadata: [String: JSONValue]?) -> String? {
        let envelope = metadata?["envelope"]?.objectValue
        guard metadata?["origin"] == nil, metadata?["mechanicalKind"] == nil, envelope?["agent"]?.stringValue == nil,
              let door = envelope?["surface"]?.stringValue.flatMap(AgentScreen.door), door != "bridge" else { return nil }
        return door
    }

    private static func uncachedRenderable(_ message: HistoryChatMessage, names: [String: String] = [:]) -> Renderable? {
        let extrasObject = message.extras?.objectValue
        let metadata = extrasObject?["metadata"]?.objectValue
        let shape = message.replayShape
        let role = shape.role, isTool = shape.isTool

        var content: String
        if isTool {
            content = ChatTranscriptEvidenceRendering.replayedReceipt(content: message.content, metadata: metadata)
            if let id = extrasObject?["id"]?.stringValue, !id.isEmpty {
                content += " [context.expand history:\(id)]"
            }
        } else if role == "assistant", extrasObject?["source"] == .string(AgentBridgeSurface.id),
                  let boundary = metadata?["workingCommentaryChars"] {
            content = boundary.exactIntegerValue.map {
                ChatSecretRedactor.redactText(ChatResponse.answerOnly(message.content, workingCommentaryCharacters: $0))
            } ?? ""
        } else {
            content = ChatSecretRedactor.redactText(message.content)
        }
        if role == "assistant", !isTool {
            content = ToolCallParser.stripProtocolDebris(content)
            if content.allSatisfy(\.isWhitespace) { content = "" }
        }
        content = ChatTranscriptEvidenceRendering.contentIncludingAttachments(
            content, attachments: metadata?["attachments"])
        guard !content.isEmpty else { return nil }
        guard let historyIdentity = message.historyIdentity(),
              let messageID = extrasObject?["id"]?.stringValue else { return nil }
        let at = message.recordedDate
        let sent = role == "user" ? SentTurnContext(metadata: metadata) : nil
        let kept = sent?.replay
        var row = Renderable(
            role: role,
            content: content,
            historyIdentity: historyIdentity,
            originLabel: role == "user"
                ? kept.map(\.origin) ?? ChatTranscriptEvidenceRendering.recordedOriginLabel(extrasObject ?? [:], role: role, names: names)
                    ?? door(metadata) : nil,
            incompleteReplyLabel: role == "assistant"
                ? ChatTranscriptEvidenceRendering.recordedIncompleteReplyLabel(extras: extrasObject, metadata: metadata) : nil,
            timestamp: message.timestamp,
            stamp: kept.map(\.stamp) ?? at.map { Self.stamp($0) },
            messageID: messageID,
            isTool: isTool,
            isInlineCardPlaceholder: shape.isInlineCardPlaceholder,
            runId: shape.runID,
            sentContext: sent,
            attachments: metadata?["attachments"]
        )
        row.opensOwnThought = opensOwnThought(message)
        row.conversation = extrasObject?["sessionId"]?.stringValue
        row.replay(words: sent?.userText)
        return row
    }

    static func opensOwnThought(_ message: HistoryChatMessage) -> Bool {
        let origin = message.extras?.objectValue?["metadata"]?.objectValue?["origin"]?.objectValue
        return shape(message).role == "user" && message.extras?.objectValue?["sessionId"] == .string(Attention.stream)
            && origin?["agent"] == .string("self") && origin?["authored"] == .string("agent")
    }

    private static let stampFormat = Mutex<DateFormatter>({
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = .autoupdatingCurrent
        format.dateFormat = "'['EEEE, MMMM d, yyyy 'at' h:mm a zzz']'"
        return format
    }())

    static func stamp(_ date: Date) -> String {
        stampFormat.withLock { $0.string(from: date) }
    }

    private static func relevantEarlierSessionSnippets(
        userMessage: String,
        sessionID: String,
        promptRenderables: [Renderable],
        candidates: [Renderable],
        deliveredHistoryIdentities: Set<String>,
        budget: ContextBudgetPolicy.Resolved
    ) -> (text: String, runs: Set<String>)? {
        guard budget.relevantChars > 0, !candidates.isEmpty else { return nil }
        let query = middleSearchQuery(userMessage: userMessage, renderables: promptRenderables, sessionID: sessionID)
        let queryTerms = Set(searchTokens(query))
        guard !queryTerms.isEmpty else { return nil }

        var docs: [(index: Int, message: Renderable, length: Int, frequencies: [String: Int])] = []
        docs.reserveCapacity(candidates.count)
        for (index, candidate) in candidates.enumerated() {
            guard !deliveredHistoryIdentities.contains(candidate.historyIdentity) else { continue }
            let counts = candidate.search.counts(for: candidate.content)
            guard counts.length > 0 else { continue }
            var frequencies: [String: Int] = [:]
            if queryTerms.count < counts.frequencies.count {
                for term in queryTerms {
                    if let count = counts.frequencies[term] { frequencies[term] = count }
                }
            } else {
                frequencies = counts.frequencies.filter { queryTerms.contains($0.key) }
            }
            docs.append((index: index, message: candidate, length: counts.length, frequencies: frequencies))
        }
        guard !docs.isEmpty else { return nil }

        let scores = MemoryRecallScoring.bm25Scores(
            queryTerms: queryTerms.sorted(),
            documents: docs.map { ($0.frequencies, $0.length) }
        )
        let ranked = zip(docs, scores).compactMap { doc, rawScore -> (index: Int, message: Renderable, score: Double)? in
            var score = rawScore
            guard score > 0 else { return nil }
            switch doc.message.role {
            case "user": score *= 1.15
            case "tool": score *= 0.85
            default: break
            }
            return (index: doc.index, message: doc.message, score: score)
        }
        .sorted {
            if $0.score == $1.score { return $0.index > $1.index }
            return $0.score > $1.score
        }
        .prefix(4)
        .sorted { $0.index < $1.index }

        guard !ranked.isEmpty else { return nil }
        var lines = ["Earlier in this conversation, beyond what you hold verbatim (open one with its pointer):"]
        var used = lines[0].count
        var added = 0
        var runs: Set<String> = []
        for hit in ranked {
            let row = hit.message
            let pointer = "[context.expand history:\(row.messageID)]"
            let words = row.isTool && row.content.hasSuffix(" " + pointer)
                ? String(row.content.dropLast(pointer.count + 1)) : row.displayContent
            let line = (row.stamp.map { $0 + " " } ?? "") + "[\(row.speaker)] "
                + cap(words, ContextBudgetPolicy.packetAtomExpandThresholdChars) + " " + pointer
            let projected = used + line.count + 1
            if added > 0 && projected > budget.relevantChars { break }
            lines.append(line)
            used = projected
            added += 1
            if let run = row.runId { runs.insert(run) }
        }
        return added > 0 ? (lines.joined(separator: "\n"), runs) : nil
    }

    private static func middleSearchQuery(
        userMessage: String,
        renderables: [Renderable],
        sessionID: String
    ) -> String {
        let current = normalize(userMessage)
        guard ContextCorrectionScope.isReferentialFollowup(current) else { return current }
        let exchange = usersLastExchange(renderables, sessionID: sessionID)
        let recent = [exchange?.asked, exchange?.answered].compactMap { $0?.content }.map(boundedRecentWords)
        return ([current] + recent).joined(separator: " ")
    }

    static func usersLastExchange(_ rows: [Renderable], sessionID: String) -> (asked: Renderable, answered: Renderable?)? {
        guard let found = lastExchangeIndices(rows, sessionID: sessionID, conversation: { $0.conversation },
                                              isUsers: { $0.isUsers }, isAgent: { $0.role == "assistant" }) else { return nil }
        return (rows[found.asked], found.answered.map { rows[$0] })
    }

    static func lastExchangeIndices<Row>(
        _ rows: [Row], sessionID: String, conversation: (Row) -> String?, isUsers: (Row) -> Bool, isAgent: (Row) -> Bool
    ) -> (asked: Int, answered: Int?)? {
        guard let at = rows.lastIndex(where: { isUsers($0) && (conversation($0) ?? sessionID) != Attention.stream }) else { return nil }
        let own = conversation(rows[at]) ?? sessionID
        return (at, rows[(at + 1)...].lastIndex { isAgent($0) && (conversation($0) ?? sessionID) == own })
    }

    package static func worldRecord(from messages: [HistoryChatMessage]) -> String? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd HH:mm"
        var seen: Set<String> = [], lines: [String] = []
        for message in messages.suffix(24).reversed() where message.role == "assistant" && lines.count < 12 {
            guard let entries = message.extras?.objectValue?["metadata"]?.objectValue?["world"]?.arrayValue else { continue }
            for entry in entries.compactMap(\.objectValue) where lines.count < 12 {
                guard let path = entry["path"]?.stringValue else { continue }
                if entry["note"] == .string("writes not listed"), path.hasSuffix(" run") { continue }
                guard seen.insert(path).inserted else { continue }
                if let note = entry["note"]?.stringValue { lines.append("- " + path + ": " + note); continue }
                guard let modified = entry["modified"]?.stringValue.flatMap({ ISO8601DateFormatter().date(from: $0) }) else { continue }
                let size = entry["folder"] == .bool(true) ? "folder"
                    : entry["bytes"]?.integerValue.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                lines.append("- " + day.string(from: modified) + " " + path + (size.map { " (" + $0 + ")" } ?? ""))
            }
        }
        guard !lines.isEmpty else { return nil }
        return """
            What your recent turns here changed in your world, newest first (files modified in the folders your writes landed in, read as each turn closed):\n
            """
            + lines.joined(separator: "\n")
    }

    private static func searchTokens(_ text: String) -> [String] {
        MemoryRecallScoring.lexicalTokens(String(text.prefix(normalizationInputCharacterCap)))
            .filter { $0.count >= 2 && !RecallLexicalNormalization.stopWords.contains($0) }
    }

    static func normalize(_ text: String) -> String {
        let bounded = text.count > normalizationInputCharacterCap
            ? String(text.prefix(normalizationInputCharacterCap))
            : text
        return flatten(ChatSecretRedactor.redactText(bounded))
    }

    private static func flatten(_ redacted: String) -> String {
        redacted.replacingOccurrences(of: "\r", with: "\n")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cap(_ text: String, _ maxCount: Int) -> String {
        guard text.count > maxCount else { return text }
        return String(text.prefix(max(0, maxCount))) + "..."
    }

    private static func hardCap(_ text: String, _ maxCount: Int) -> String {
        guard maxCount > 0 else { return "" }
        guard text.count > maxCount else { return text }
        if maxCount <= 3 { return String(text.prefix(maxCount)) }
        return String(text.prefix(maxCount - 3)) + "..."
    }
}
