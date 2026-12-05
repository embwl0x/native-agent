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
// Blueprint: | `SessionHistoryPromptRenderer.swift` | `renderDetailed`, `recallQuery`; `Renderable.replay(words:)`, the one form every replayed row takes. |

public enum SessionHistoryPromptRenderer {
    static let recallQueryCharCap = 1_200
    /// Bound normalization while reserving look-ahead for whitespace collapse and secret matching.
    private static let normalizationInputCharacterCap = 8_000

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
        package var runId: String? = nil
        /// Wire context belongs only to structured replay and its budget; other prose reads content.
        package var sentContext: SentTurnContext? = nil
        var attachments: JSONValue? = nil
        fileprivate(set) var replayed = ""

        /// Display provenance must not alter lexical relevance, roles or authority.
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
    }

    package static func renderDetailed(
        renderables: [Renderable],
        deliveredHistoryIdentities: Set<String>,
        userMessage: String,
        historyLimit: Int,
        budget: ContextBudgetPolicy.Resolved
    ) -> (text: String?, leads: Int) {
        let cappedLimit = max(0, historyLimit)
        guard cappedLimit > 0 else { return (nil, 0) }

        guard !renderables.isEmpty else { return (nil, 0) }

        var sections: [String] = [
            "Earlier messages are history, not live readings; recheck anything current before relying on it."
        ]
        let leads = relevantEarlierSessionSnippets(
            userMessage: userMessage,
            promptRenderables: renderables,
            candidates: renderables,
            deliveredHistoryIdentities: deliveredHistoryIdentities,
            budget: budget
        )
        if let leads {
            sections.append(leads.text)
        }
        return (sections.joined(separator: "\n\n"), leads?.count ?? 0)
    }

    package static func recallQuery(
        userMessage: String,
        renderables: [Renderable],
        cap maxCount: Int = recallQueryCharCap
    ) -> String {
        let currentUser = normalize(userMessage)
        let userAssistant = renderables.filter { $0.role == "user" || $0.role == "assistant" }

        guard !currentUser.isEmpty || !userAssistant.isEmpty else { return "" }

        let anchors = Array(userAssistant.prefix(3))
        let latestUser = userAssistant.reversed().first { $0.role == "user" }
        let latestAssistant = userAssistant.reversed().first { $0.role == "assistant" }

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
                .map { "[\($0.role)] \(cap($0.content, 180))" }
                .joined(separator: " | ")
            lines.append("Initial anchors: \(rendered)")
        }

        return hardCap(lines.joined(separator: "\n"), maxCount)
    }

    /// Resolve short references only against current-session history; independent questions and greetings keep the raw query.
    package static func semanticRecallQuery(userMessage: String, recentTurns: [String]) -> String {
        guard ContextCorrectionScope.isReferentialFollowup(userMessage),
              !recentTurns.isEmpty else { return userMessage }
        // A qualification or revised limit often comes at the end. Keep both ends within the same recall budget.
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
        // Only a contact's own row needs the saved names; every other row keeps its cached rendering.
        var names: [String: String]?
        var rows: [Renderable] = []
        for message in messages {
            if cacheableOnly && Task.isCancelled { break }
            guard message.role == "user", let fields = message.extras?.objectValue, ContactThread.Line(fields).source != nil else {
                if let row = renderable(message) { rows.append(row) }
                continue
            }
            if cacheableOnly { continue }
            if names == nil { names = ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot) }
            if let row = uncachedRenderable(message, names: names ?? [:]) { rows.append(row) }
        }
        return rows
    }

    private static func uncachedRenderable(_ message: HistoryChatMessage, names: [String: String] = [:]) -> Renderable? {
        let rawRole = message.role
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let extrasObject = message.extras?.objectValue
        let metadata = extrasObject?["metadata"]?.objectValue
        let role = metadata?["mechanicalKind"] == .string(CognitiveMechanicalRowKind.systemRow.rawValue)
            ? "runtime" : (rawRole.isEmpty ? "message" : rawRole)
        let kind = metadata?["kind"]?.stringValue?.lowercased() ?? ""
        let isTool = role == "tool" || kind == "tool_use"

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
        // Attachment identity survives even when the caption is empty; history never reads its bytes.
        content = ChatTranscriptEvidenceRendering.contentIncludingAttachments(
            content, attachments: metadata?["attachments"])
        guard !content.isEmpty else { return nil }
        guard let historyIdentity = message.historyIdentity(),
              let messageID = extrasObject?["id"]?.stringValue else { return nil }
        let at = NativeTimestampFormat.parseISO8601FractionalFirst(message.timestamp)
        let sent = role == "user" ? SentTurnContext(metadata: metadata) : nil
        var row = Renderable(
            role: role,
            content: content,
            historyIdentity: historyIdentity,
            originLabel: role == "user"
                ? ChatTranscriptEvidenceRendering.recordedOriginLabel(extrasObject ?? [:], role: role, names: names) : nil,
            incompleteReplyLabel: role == "assistant"
                ? ChatTranscriptEvidenceRendering.recordedIncompleteReplyLabel(extras: extrasObject, metadata: metadata) : nil,
            timestamp: message.timestamp,
            stamp: at.map { Self.stamp($0) },
            messageID: messageID,
            isTool: isTool,
            runId: extrasObject?["runId"]?.stringValue ?? metadata?["runId"]?.stringValue,
            sentContext: sent,
            attachments: metadata?["attachments"]
        )
        row.replay(words: sent?.userText)
        return row
    }

    private static let stampFormat = Mutex<DateFormatter>({
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = .autoupdatingCurrent
        format.dateFormat = "'['EEEE, MMMM d, yyyy 'at' h:mm a zzz']'"
        return format
    }())

    /// Absolute local time spelled like the clock line, so a past exchange reads as when it happened.
    static func stamp(_ date: Date) -> String {
        stampFormat.withLock { $0.string(from: date) }
    }

    private static func relevantEarlierSessionSnippets(
        userMessage: String,
        promptRenderables: [Renderable],
        candidates: [Renderable],
        deliveredHistoryIdentities: Set<String>,
        budget: ContextBudgetPolicy.Resolved
    ) -> (text: String, count: Int)? {
        guard budget.relevantChars > 0, !candidates.isEmpty else { return nil }
        let query = middleSearchQuery(userMessage: userMessage, renderables: promptRenderables)
        let queryTerms = Set(searchTokens(query))
        guard !queryTerms.isEmpty else { return nil }

        var docs: [(index: Int, message: Renderable, length: Int, frequencies: [String: Int])] = []
        docs.reserveCapacity(candidates.count)
        for (index, candidate) in candidates.enumerated() {
            guard !deliveredHistoryIdentities.contains(candidate.historyIdentity) else { continue }
            let tokens = searchTokens(candidate.content)
            guard !tokens.isEmpty else { continue }
            var frequencies: [String: Int] = [:]
            for token in tokens where queryTerms.contains(token) { frequencies[token, default: 0] += 1 }
            docs.append((index: index, message: candidate, length: tokens.count, frequencies: frequencies))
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
        for hit in ranked {
            let row = hit.message
            let pointer = "[context.expand history:\(row.messageID)]"
            let words = row.isTool && row.content.hasSuffix(" " + pointer)
                ? String(row.content.dropLast(pointer.count + 1)) : row.displayContent
            let line = (row.stamp.map { $0 + " " } ?? "") + "[\(row.role)] "
                + cap(words, ContextBudgetPolicy.packetAtomExpandThresholdChars) + " " + pointer
            let projected = used + line.count + 1
            if added > 0 && projected > budget.relevantChars { break }
            lines.append(line)
            used = projected
            added += 1
        }
        return added > 0 ? (lines.joined(separator: "\n"), added) : nil
    }

    private static func middleSearchQuery(
        userMessage: String,
        renderables: [Renderable]
    ) -> String {
        let current = normalize(userMessage)
        guard ContextCorrectionScope.isReferentialFollowup(current) else { return current }
        let latestUser = renderables.last { $0.role == "user" }
        let latestAssistant = renderables.last { $0.role == "assistant" }
        let recent = [latestUser, latestAssistant].compactMap { $0?.content }.map(boundedRecentWords)
        return ([current] + recent).joined(separator: " ")
    }

    /// Use each turn's closing file evidence, newest per file first; never treat a historical record as a current disk read.
    package static func worldRecord(from messages: [HistoryChatMessage]) -> String? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd HH:mm"
        var seen: Set<String> = [], lines: [String] = []
        for message in messages.reversed() where message.role == "assistant" && lines.count < 12 {
            guard let entries = message.extras?.objectValue?["metadata"]?.objectValue?["world"]?.arrayValue else { continue }
            for entry in entries.compactMap(\.objectValue) where lines.count < 12 {
                guard let path = entry["path"]?.stringValue else { continue }
                // Older turns recorded any effectful script step as "<run>: writes not listed"; that note named no file.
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
