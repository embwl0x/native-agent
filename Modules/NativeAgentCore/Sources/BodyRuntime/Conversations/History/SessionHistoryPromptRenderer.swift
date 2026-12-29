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
// Blueprint: | `SessionHistoryPromptRenderer.swift` | Share each row's shape across lineage and replay, resolve contact names at reading, lay what the user held and the draft they revised before their words (`hand`, never part of the words a search or recall reads) and recall the user's last exchange outside the mind stream. Whole-input-cache routes also send the live user row in replay form |

public enum SessionHistoryPromptRenderer {
    static let recallQueryCharCap = 1_200
    private static let normalizationInputCharacterCap = 8_000

    package final class Renderable: Sendable {
        let address: String?
        let role: String
        let content: String
        let spoken: String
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

        fileprivate init(address: String?, role: String, content: String, spoken: String, place: HistoryPlace, originLabel: String?, incompleteReplyLabel: String?,
                         timestamp: String, stamp: String?, shape: Shape, sentWords: String?, attached: String?,
                         opensOwnThought: Bool, conversation: String?, inHand: InHand?, heard: HeardTo?,
                         revision: String?, crossing: String?, words exact: String?) {
            self.address = address
            self.role = role
            self.content = content
            self.spoken = spoken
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
            let original = revision == nil ? hand : HeardTo.toldAbove(inHand, heard, revision: DraftRevision.attribution)
            let past = crossing.map { Self.held(original, "[\($0)]") } ?? original
            let replayed = Self.held(past, Self.replayed(Self.sentBody(exact, else: content, attached: attached), originLabel: originLabel,
                                                         incompleteReplyLabel: incompleteReplyLabel))
            self.replayed = replayed
            let extra = shape.isMoment ? 0 : address?.count ?? 0
            width = replayed.isEmpty ? 0 : extra + Self.wire(replayed, role: role, shape.isTool, moment: shape.isMoment, stamp: stamp).count
        }

        var messageID: String { place.message }
        var speaker: String { opensOwnThought ? "thought" : isMoment ? "moment" : role }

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

        var wire: String { (isMoment ? "" : address ?? "") + Self.wire(replayed, role: role, isTool, moment: isMoment, stamp: stamp) }

        func replayedUserText(words exact: String) -> String {
            (address ?? "") + Self.stamped(Self.held(hand, Self.replayed(Self.sentBody(exact, else: content, attached: attached), originLabel: originLabel,
                                                       incompleteReplyLabel: incompleteReplyLabel)), stamp)
        }

        static func held(_ hand: String?, _ words: String) -> String {
            hand.map { $0 + "\n" + words } ?? words
        }

        private static func sentBody(_ exact: String?, else content: String, attached: String?) -> String {
            exact.map { ChatTranscriptEvidenceRendering.marked(ChatSecretRedactor.redactText($0), attached: attached) } ?? content
        }

        var heldBytes: Int {
            let texts = [address, content, spoken == content ? nil : spoken, replayed == content ? nil : replayed, sentWords, attached, hand, historyIdentity, stamp, originLabel]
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

    package static func renderable(_ message: HistoryChatMessage) throws -> Renderable? {
        try renderable(message, names: [:])
    }

    package static func renderable(_ message: HistoryChatMessage, dataRoot: URL) throws -> Renderable? {
        try renderable(message, names: names(for: [message], dataRoot: dataRoot))
    }

    static func renderable(_ message: HistoryChatMessage, names: [String: String]) throws -> Renderable? {
        try message.row.rendered(message.needsContactName ? names : [:], address: message.address) { render(message, from: try message.passing(), names: names) }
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
        let spoken = content
        content = ChatTranscriptEvidenceRendering.contentIncludingAttachments(
            content, attachments: metadata?["attachments"])
        guard !content.isEmpty else { return nil }
        guard let place = HistoryPlace(message) else { return nil }
        let at = message.recordedDate
        let sent = role == "user" ? SentTurnContext(metadata: metadata) : nil
        let kept = sent?.replay
        return Renderable(
            address: message.address, role: role,
            content: content,
            spoken: spoken,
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
            crossing: role == "user" ? metadata?[CrossedMessage.reading]?.nonblankString : nil,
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
}
