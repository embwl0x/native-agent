import Foundation
import MindCore
import CryptoKit
import NativeAgentCore
import NativeAgentShared
import os
import PersistenceCore
import SenseCore
import ProviderRouting
import MacNerves
// Blueprint: | `SessionHistoryPromptRenderer.swift` | Share each row's shape across lineage and replay, resolve contact names at reading, lay what the user held and the draft they revised before their words (`hand`, never part of the words a search, lead or recall reads), render earlier leads and recall the user's last exchange outside the mind stream. Whole-input-cache routes also send the live user row in replay form |

public enum SessionHistoryPromptRenderer {
    static let recallQueryCharCap = 1_200
    private static let normalizationInputCharacterCap = 8_000

    package final class Renderable: Sendable {
        let role: String
        let content: String
        let place: HistoryPlace
        let historyIdentity: String
        let originLabel: String?
        let incompleteReplyLabel: String?
        let timestamp: String
        let stamp: String?
        package let isTool: Bool
        let isInlineCardPlaceholder: Bool
        let isMoment: Bool
        private let isSettled: Bool
        package let runId: String?
        private let sentWords: String?
        private let attached: String?
        let opensOwnThought: Bool
        let conversation: String?
        let hand: String?
        let replayed: String
        let width: Int

        fileprivate init(role: String, content: String, place: HistoryPlace, originLabel: String?, incompleteReplyLabel: String?,
                         timestamp: String, stamp: String?, shape: Shape, sentWords: String?, attached: String?,
                         opensOwnThought: Bool, conversation: String?, inHand: InHand?, heard: HeardTo?,
                         revision: String?, words exact: String?) {
            self.role = role
            self.content = content
            self.place = place
            historyIdentity = place.identity
            self.originLabel = originLabel
            self.incompleteReplyLabel = incompleteReplyLabel
            self.timestamp = timestamp
            self.stamp = stamp
            isTool = shape.isTool
            isInlineCardPlaceholder = shape.isInlineCardPlaceholder
            isMoment = shape.isMoment
            isSettled = shape.isSettled
            runId = shape.runID
            self.sentWords = sentWords
            self.attached = attached
            self.opensOwnThought = opensOwnThought
            self.conversation = conversation
            hand = HeardTo.toldAbove(inHand, heard, revision: revision)
            let past = revision == nil ? hand : HeardTo.toldAbove(inHand, heard, revision: DraftRevision.attribution)
            let replayed = Self.held(past, Self.replayed(Self.sentBody(exact, else: content, attached: attached), originLabel: originLabel,
                                                         incompleteReplyLabel: incompleteReplyLabel))
            self.replayed = replayed
            width = replayed.isEmpty ? 0 : Self.wire(replayed, role: role, shape.isTool, moment: shape.isMoment, stamp: stamp).count
        }

        var messageID: String { place.message }
        var speaker: String { opensOwnThought ? "thought" : isMoment ? "moment" : role }
        var isUsers: Bool { role == "user" && !opensOwnThought }

        var boundaryRunID: String? {
            isInlineCardPlaceholder ? nil : runId
        }

        var searchedWords: String {
            let pointer = " " + (isSettled ? place.pointer : "[context.expand history:\(messageID)]")
            return isTool && content.hasSuffix(pointer) ? String(content.dropLast(pointer.count))
                : Self.sentBody(sentWords, else: content, attached: attached)
        }

        var displayContent: String {
            ChatTranscriptEvidenceRendering.displayContent(
                content, originLabel: originLabel, incompleteReplyLabel: incompleteReplyLabel)
        }

        var wire: String { Self.wire(replayed, role: role, isTool, moment: isMoment, stamp: stamp) }

        func replayedUserText(words exact: String) -> String {
            Self.stamped(Self.held(hand, Self.replayed(Self.sentBody(exact, else: content, attached: attached), originLabel: originLabel,
                                                       incompleteReplyLabel: incompleteReplyLabel)), stamp)
        }

        static func held(_ hand: String?, _ words: String) -> String {
            hand.map { $0 + "\n" + words } ?? words
        }

        private static func sentBody(_ exact: String?, else content: String, attached: String?) -> String {
            exact.map { ChatTranscriptEvidenceRendering.marked(ChatSecretRedactor.redactText($0), attached: attached) } ?? content
        }

        var heldBytes: Int {
            let texts = [content, replayed == content ? nil : replayed, sentWords, attached, hand, historyIdentity, stamp, originLabel]
            return 512 + texts.reduce(0) { $0 + ($1?.heldBytes ?? 0) }
        }

        private static func replayed(_ body: String, originLabel: String?, incompleteReplyLabel: String?) -> String {
            ChatTranscriptEvidenceRendering.displayContent(
                body, originLabel: originLabel.flatMap { body.hasPrefix("[origin: \($0)]") ? nil : $0 }, incompleteReplyLabel: incompleteReplyLabel)
        }

        private static func wire(_ replayed: String, role: String, _ isTool: Bool, moment: Bool, stamp: String?) -> String {
            if moment { return stamped(replayed, stamp) }
            if isTool || role == "assistant" { return replayed }
            return role == "user" ? stamped(replayed, stamp) : "[\(role)] " + replayed
        }

        private static func stamped(_ replayed: String, _ stamp: String?) -> String {
            stamp.map { $0 + "\n" + replayed } ?? replayed
        }
    }

    struct Earlier: Sendable {
        static let heading = "Earlier, beyond what you hold verbatim (open one with its pointer):"
        var passages: [(place: HistoryPlace, line: String)] = []

        func text(besides pointer: String?) -> String {
            let warning = "Earlier messages are history, not live readings; recheck anything current before relying on it."
            let lines = passages.filter { $0.place.locator != pointer }.map(\.line)
            return lines.isEmpty ? warning : warning + "\n\n" + ([Self.heading] + lines).joined(separator: "\n")
        }
    }

    package static func recallQuery(
        userMessage: String,
        renderables: [Renderable],
        sessionID: String,
        cap maxCount: Int = recallQueryCharCap
    ) -> String {
        let currentUser = normalize(userMessage)
        let anchors = Array(renderables.lazy.filter { $0.role == "user" || $0.role == "assistant" }.prefix(3))

        guard !currentUser.isEmpty || !anchors.isEmpty else { return "" }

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
        guard !recentTurns.isEmpty else { return userMessage }
        let recent = recentTurns.suffix(2).map(boundedRecentWords).joined(separator: "\n")
        return String(userMessage.prefix(400)) + "\nRecent conversation:\n" + recent
    }

    private static func boundedRecentWords(_ text: String) -> String {
        text.count <= 600 ? text : String(text.prefix(398)) + "… " + String(text.suffix(200))
    }

    package static func renderable(_ message: HistoryChatMessage) throws -> Renderable? {
        try renderable(message, names: [:])
    }

    package static func renderable(_ message: HistoryChatMessage, dataRoot: URL) throws -> Renderable? {
        try renderable(message, names: names(for: [message], dataRoot: dataRoot))
    }

    static func renderable(_ message: HistoryChatMessage, names: [String: String]) throws -> Renderable? {
        try message.row.rendered(message.needsContactName ? names : [:]) { render(message, from: try message.passing(), names: names) }
    }

    static func lay(_ message: HistoryChatMessage, from saved: @autoclosure () throws -> JSONValue?) throws {
        if message.replayShape.isInvocation {
            _ = try message.row.worked { .init(content: message.content, metadata: try saved()?.objectValue?["metadata"]?.objectValue) }
            return
        }
        guard !message.needsContactName else { return }
        _ = try message.row.rendered([:]) { render(message, from: try saved(), names: [:]) }
    }

    static func names(for messages: [HistoryChatMessage], dataRoot: URL) -> [String: String] {
        messages.contains(where: \.needsContactName) ? ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot) : [:]
    }

    struct Shape: Sendable {
        let role: String
        let isTool: Bool
        let isInlineCardPlaceholder: Bool
        let isInvocation: Bool
        let isSettled: Bool
        let isMoment: Bool
        let runID: String?
        let hasRun: Bool

        init(role saved: String, fields: [String: JSONValue]) {
            let rawRole = saved.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let metadata = fields["metadata"]?.objectValue
            role = metadata?["mechanicalKind"] == .string(CognitiveMechanicalRowKind.systemRow.rawValue)
                ? "runtime" : (rawRole.isEmpty ? "message" : rawRole)
            isTool = role == "tool" || metadata?["kind"]?.stringValue?.lowercased() == "tool_use"
            isInlineCardPlaceholder = role == "tool" && ChatTranscriptEvidenceRendering.isInlineCardPlaceholder(metadata)
            isInvocation = ChatTranscriptEvidenceRendering.isInvocation(metadata)
            let kind = metadata?["kind"]?.stringValue
            isMoment = kind == SettledMoment.momentKind
            isSettled = isMoment || kind == SettledMoment.workKind
            runID = fields["runId"]?.stringValue ?? metadata?["runId"]?.stringValue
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

    private static func render(_ message: HistoryChatMessage, from saved: JSONValue?, names: [String: String]) -> Renderable? {
        let extrasObject = saved?.objectValue
        let metadata = extrasObject?["metadata"]?.objectValue
        let shape = message.replayShape
        let role = shape.role, isTool = shape.isTool

        var content: String
        if isTool {
            content = ChatTranscriptEvidenceRendering.replayedReceipt(content: message.content, metadata: metadata)
            if shape.isSettled, let place = HistoryPlace(message) {
                content += " " + place.pointer
            } else if let id = extrasObject?["id"]?.stringValue, !id.isEmpty {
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
        guard let place = HistoryPlace(message) else { return nil }
        let at = message.recordedDate
        let sent = role == "user" ? SentTurnContext(metadata: metadata) : nil
        let kept = sent?.replay
        return Renderable(
            role: role,
            content: content,
            place: place,
            originLabel: role == "user"
                ? kept.map(\.origin) ?? ChatTranscriptEvidenceRendering.recordedOriginLabel(extrasObject ?? [:], role: role, names: names)
                    ?? door(metadata) : nil,
            incompleteReplyLabel: role == "assistant"
                ? ChatTranscriptEvidenceRendering.recordedIncompleteReplyLabel(extras: extrasObject, metadata: metadata) : nil,
            timestamp: message.timestamp,
            stamp: kept.map(\.stamp) ?? at.map { Self.stamp($0) },
            shape: shape,
            sentWords: sent?.userText.map { $0 == message.content ? message.content : $0 },
            attached: ChatTranscriptEvidenceRendering.attachmentMarker(metadata?["attachments"]),
            opensOwnThought: opensOwnThought(message),
            conversation: message.session,
            inHand: role == "user" ? InHand.recorded(in: metadata) : nil,
            heard: role == "user" ? HeardTo.recorded(in: metadata) : nil,
            revision: role == "user" ? DraftRevision.comparison(in: metadata, edit: message.content) : nil,
            words: sent?.settledText.map { $0 + " " + place.pointer } ?? sent?.userText
        )
    }

    static func opensOwnThought(_ message: HistoryChatMessage) -> Bool {
        let origin = message.facts["origin"]?.objectValue
        return shape(message).role == "user" && message.session == Attention.stream
            && origin?["agent"] == .string("self") && origin?["authored"] == .string("agent")
    }

    private static let stampFormat = Date.FormatStyle(date: .complete, time: .shortened, locale: UserLocale.current,
                                                      calendar: Calendar(identifier: .gregorian)).timeZone()

    static func stamp(_ date: Date) -> String {
        "[" + UserLocale.words(date, stampFormat) + "]"
    }

    static func renderDetailed(
        _ laid: LaidHistory,
        picture: HistoryPicture?,
        deliveredHistoryIdentities: Set<String>,
        userMessage: String,
        sessionID: String,
        conversations: [String: String],
        historyLimit: Int,
        budget: ContextBudgetPolicy.Resolved
    ) -> Earlier? {
        guard historyLimit > 0, !laid.rendered.isEmpty else { return nil }
        var leads = Earlier()
        guard budget.relevantChars > 0 else { return leads }
        let messageTerms = Set(HistoryPassages.terms(userMessage))
        guard !messageTerms.isEmpty else { return leads }
        let exchange = usersLastExchange(laid.rendered, sessionID: sessionID)
        let recent = Set([exchange?.asked, exchange?.answered].compactMap { $0?.content }.map(boundedRecentWords).flatMap(HistoryPassages.terms))
            .subtracting(messageTerms).sorted()
        let rarity = try? picture?.rarity(of: recent)
        let recentTerms = recent.filter { (rarity?[$0] ?? 1) >= ContextSelectionConfiguration.topicWeight }
        let queryTerms = messageTerms.sorted() + recentTerms

        var said = SaidLines(), filed = HistoryPassages()
        if let picture, let asked = try? picture.passages(for: queryTerms, parts: false) { (said, filed) = (picture.said, asked) }
        var own = [Bool](repeating: false, count: laid.passages.rows), saved = [Bool](repeating: false, count: said.lines.count)
        var places: [Int: Int] = [:], unheld: [Int] = []
        for (at, row) in laid.rendered.enumerated().prefix(own.count) where !deliveredHistoryIdentities.contains(row.historyIdentity) {
            guard let line = laid.savedLines[at] else { own[at] = true; continue }
            if let number = said.place(of: line) {
                saved[number] = true
                places[number] = at
            } else { unheld.append(at) }
        }
        var beside = HistoryPassages()
        beside.admit(unheld.map { laid.rendered[$0] }.inParallel { HistoryPassages.Words($0.searchedWords) })
        let found = HistoryPassages.best(for: messageTerms.sorted(), after: recentTerms, in: [
            (laid.passages, own), (filed, saved), (beside, [Bool](repeating: true, count: unheld.count)),
        ], parts: false)
        let ranked = found.compactMap { hit -> (message: Renderable, index: Int, passage: Int, score: Double)? in
            guard let at = hit.source == 0 ? hit.row : hit.source == 1 ? places[hit.row] : unheld[hit.row] else { return nil }
            let message = laid.rendered[at]
            let weight = switch message.role {
            case "user": 1.15
            case "tool": 0.85
            default: 1.0
            }
            return (message, at, hit.passage, hit.score * weight)
        }
        .sorted { ($0.score, $0.index) > ($1.score, $1.index) }
        .prefix(4)
        .sorted { $0.index < $1.index }

        var used = Earlier.heading.count
        for hit in ranked {
            let row = hit.message
            let chat = row.isMoment || row.conversation == sessionID ? nil : row.conversation.flatMap { conversations[$0] }
            let said = row.searchedWords
            guard let passage = HistoryPassages.range(of: hit.passage, in: said) else { continue }
            let words = ChatTranscriptEvidenceRendering.displayContent(HistoryPassages.excerpt(passage, of: said),
                originLabel: row.originLabel, incompleteReplyLabel: row.incompleteReplyLabel)
            let line = (row.stamp.map { $0 + " " } ?? "") + "[\(row.speaker)\(chat.map { " in \"\(cap(normalize($0), 60))\"" } ?? "")] "
                + words + " " + row.place.pointer
            let projected = used + line.count + 1
            if !leads.passages.isEmpty && projected > budget.relevantChars { break }
            leads.passages.append((row.place, line))
            used = projected
        }
        return leads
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

    package static func worldRecord(from messages: [HistoryChatMessage]) throws -> String? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd HH:mm"
        var seen: Set<String> = [], lines: [String] = []
        for message in messages.suffix(24).reversed() where message.role == "assistant" && lines.count < 12 {
            guard let entries = try message.extras?.objectValue?["metadata"]?.objectValue?["world"]?.arrayValue else { continue }
            for entry in entries.compactMap(\.objectValue) where lines.count < 12 {
                guard let path = entry["path"]?.stringValue else { continue }
                if entry["note"] == .string("writes not listed"), path.hasSuffix(" run") { continue }
                guard seen.insert(path).inserted else { continue }
                if let note = entry["note"]?.stringValue { lines.append("- " + path + ": " + note); continue }
                guard let modified = entry["modified"]?.stringValue.flatMap({ NativeTimestampFormat.parsePlainISO8601($0) }) else { continue }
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
