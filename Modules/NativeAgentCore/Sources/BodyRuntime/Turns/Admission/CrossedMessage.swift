import Foundation
import Synchronization
import MacNerves
import DeskCore
import NativeAgentCore
import NativeAgentShared
import MindCore
import PersistenceCore
import SenseCore
// Blueprint: | `CrossedMessage.swift` | Read the sending conversation against the receiving one at admission. Hold that reading on the user's row, and the open act's outcome there once, independently of delivery |

enum CrossedMessage {
    static let reading = "crossedReading"
    static let outcome = "crossedOutcome"
    static let act = "crossedAct"
    static let invocation = "toolInvocationId"
    static let trace = "toolTurnId"

    private static func view(_ row: HistoryChatMessage, in session: String) -> MessageViewpoint? {
        guard row.role == "user", row.row.savedSession == session, let raw = row.facts[MessageViewpoint.key],
              MessageAttribution.recorded(in: row.facts)?.speaker == .owner else { return nil }
        return (try? raw.decoded(as: MessageViewpoint.self))?.checked(in: session)
    }

    private static func matches(_ op: MessageViewpoint.Operation, _ tool: HistoryChatMessage) -> Bool {
        guard let turn = tool.facts[trace]?.nonblankString, let run = tool.savedRunID, !run.isEmpty,
              tool.facts[invocation] == .string(op.invocation) else { return false }
        return op.turn == turn || op.run == run
    }

    private static func operation(_ op: MessageViewpoint.Operation, in session: String,
                                  rows: [HistoryChatMessage]) -> HistoryChatMessage? {
        var found: HistoryChatMessage?
        for row in rows where row.role == "tool" && row.row.savedSession == session && matches(op, row) {
            guard found == nil else { return nil }
            found = row
        }
        return found
    }

    private static func first(among rows: [HistoryChatMessage], for tool: HistoryChatMessage, in session: String) -> HistoryChatMessage? {
        rows.first { row in
            guard let op = view(row, in: session)?.operation else { return false }
            return matches(op, tool)
        }
    }

    private static func receipt(_ tool: HistoryChatMessage, for op: MessageViewpoint.Operation) -> (JSONValue, TranscriptQuietLine)? {
        guard let value = try? tool.opened()["metadata"]?.objectValue?[act],
              let line = try? value.decoded(as: TranscriptQuietLine.self),
              line.id == "crossed-" + op.invocation, line.place == nil,
              !line.words.isEmpty, line.words.count <= 320, (line.detail?.count ?? 0) <= 2400 else { return nil }
        return (value, line)
    }

    static func take(_ turn: Turn, in session: String?, reader: Turn? = nil, prose: String = "") async -> String? {
        guard let session, turn.rows.viewpoint != nil || turn.resumingCheckpoint != nil,
              turn.rows.replacementAssistantMessageID == nil, turn.rows.hiddenInput == nil else { return nil }
        guard NativeAgentChatSessionID.normalizedPathComponent(session) == session else { return nil }
        let path = DataRootPaths.liveTranscript(session, in: turn.dataRoot)
        let live = reader?.replyRow?.messageId(turn: reader?.id, session: session)
        do {
            return try await DurableFiles.withFileLock(path) { () async throws -> String? in
                let saved = try await StandingTranscripts.saved(at: path)
                let rows = saved.rows
                let submitted = rows.filter { $0.role == "user" && $0.savedRunID == turn.run && $0.row.savedSession == session }
                guard saved.cardMayBeUnread == nil, submitted.count == 1, let user = submitted.first,
                      let view = Self.view(user, in: session),
                      turn.rows.pinnedUserMessageID == nil || user.savedMessageID == turn.rows.pinnedUserMessageID else { return nil }
                if let held = user.facts[reading]?.stringValue { return held }
                guard turn.resumingCheckpoint == nil else { return nil }
                if let bound = try MessageDelivery.reader(of: user) {
                    let taking = reader ?? turn
                    guard bound.turnID == taking.id, bound.runID == taking.run else { return nil }
                }
                var pieces: [String] = []
                if let answer = words(view, rows: rows, live: live, prose: prose) { pieces.append(answer) }
                var quiet: JSONValue?
                if let op = view.operation, let tool = operation(op, in: session, rows: rows),
                   let (value, line) = receipt(tool, for: op) {
                    pieces.append("This was still open on the user's screen. " + line.words)
                    if first(among: rows, for: tool, in: session)?.mark == user.mark { quiet = value }
                }
                guard !pieces.isEmpty else { return nil }
                let line = pieces.joined(separator: " ")
                try await saved.note(over: user) { fields in
                    var meta = fields["metadata"]?.objectValue ?? [:]
                    meta[reading] = .string(line)
                    if let quiet { meta[outcome] = quiet }
                    fields["metadata"] = .object(meta)
                }
                if quiet != nil { changed(session) }
                return line
            }
        } catch {
            ModuleLog.app("[chat] Couldn't read the crossing: %@", error.localizedDescription)
            return nil
        }
    }

    static func withOutcome(_ row: JSONValue, in session: String, among saved: StandingTranscripts.Saved) -> JSONValue {
        guard var fields = row.objectValue, var meta = fields["metadata"]?.objectValue, saved.cardMayBeUnread == nil,
              let raw = meta[MessageViewpoint.key], MessageAttribution.recorded(in: meta)?.speaker == .owner,
              let op = (try? raw.decoded(as: MessageViewpoint.self))?.checked(in: session)?.operation,
              let tool = operation(op, in: session, rows: saved.rows), first(among: saved.rows, for: tool, in: session) == nil,
              let (value, _) = receipt(tool, for: op) else { return row }
        meta[outcome] = value
        fields["metadata"] = .object(meta)
        return .object(fields)
    }

    final class Settled: TurnPart, Sendable {
        static let unset: Settled? = nil
        let beforeRow = Mutex<[String: JSONValue]>([:])
    }

    static func append(_ row: JSONValue, at path: URL, turn: Turn?) async throws {
        guard var fields = row.objectValue, fields["role"] == .string("tool"), let session = fields["sessionId"]?.nonblankString,
              var meta = fields["metadata"]?.objectValue, let id = meta[invocation]?.nonblankString,
              let turn, meta[trace] == .string(turn.id), fields["runId"] == .string(turn.run) else {
            try await ContactThread.append(row, to: path)
            return
        }
        if let settled = turn[Settled.self]?.beforeRow.withLock({ $0.removeValue(forKey: id) }) {
            meta[act] = settled == .null ? nil : settled
            fields["metadata"] = .object(meta)
        }
        let tool = JSONValue.object(fields)
        guard let value = meta[act] else {
            try await ContactThread.append(tool, to: path)
            return
        }
        let op = MessageViewpoint.Operation(turn: turn.id, invocation: id)
        guard let saved = try? await StandingTranscripts.saved(at: path),
              saved.cardMayBeUnread == nil, operation(op, in: session, rows: saved.rows) == nil,
              let user = saved.rows.first(where: {
                  guard let open = view($0, in: session)?.operation else { return false }
                  return open.invocation == id && (open.turn == turn.id || open.run == turn.run)
              }), user.row.identity != nil, let updated = try? withValue(value, on: user, key: outcome) else {
            try await ContactThread.append(tool, to: path)
            return
        }
        try await saved.note([(user, updated)], adding: tool)
        changed(session)
    }

    private static func withValue(_ value: JSONValue?, on row: HistoryChatMessage, key: String) throws -> [String: JSONValue] {
        var fields = try row.opened()
        var meta = fields["metadata"]?.objectValue ?? [:]
        meta[key] = value
        fields["metadata"] = .object(meta)
        return fields
    }

    static func settle(_ call: TurnEngine.PreparedToolCall, result: JSONValue, turn: Turn) async {
        guard let session = ChatToolSessionInjection.currentSession(turn: turn),
              NativeAgentChatSessionID.normalizedPathComponent(session) == session else { return }
        let path = DataRootPaths.liveTranscript(session, in: turn.dataRoot)
        let input = MacInjectionArgRedaction.redactedPayload(tool: call.internalName,
            payload: ChatSecretRedactor.redactValue(.object(call.dispatchInput)), turn: turn).objectValue ?? [:]
        let tool = call.ranCall.tool
        let safe = MacInjectionResultRedaction.redacted(tool: tool, result: MacScreenViewResultRedaction.redacted(
            tool: tool, result: ChatSecretRedactor.redactValue(result)), turn: turn).objectValue ?? [:]
        let name = ChatTranscriptEvidenceRendering.callName(call.internalName, call.dispatchInput)
        let steps = ReceiptSteps(call: name, input: input, result: safe)
        let line = ReceiptSteps.crossed(tool: call.internalName, input: input, result: safe, steps: steps, invocation: call.invocationID, turn: turn)
        do {
            let value = try line.map { try JSONValue.fromEncodable($0) }
            let updated = try await DurableFiles.withFileLock(path) { () async throws -> Bool in
                let saved = try await StandingTranscripts.saved(at: path)
                guard saved.cardMayBeUnread == nil else { return false }
                let op = MessageViewpoint.Operation(turn: turn.id, invocation: call.invocationID)
                guard let row = operation(op, in: session, rows: saved.rows), row.savedRunID == turn.run else {
                    turn[Settled.self]?.beforeRow.withLock { $0[call.invocationID] = value ?? .null }
                    return false
                }
                var changes = [(over: row, now: try withValue(value, on: row, key: act))]
                if let user = first(among: saved.rows, for: row, in: session) {
                    changes.append((user, try withValue(value, on: user, key: outcome)))
                }
                try await saved.note(changes)
                return true
            }
            if updated { changed(session) }
        } catch { ModuleLog.app("[chat] Couldn't attach the settled action: %@", error.localizedDescription) }
    }

    private static func words(_ view: MessageViewpoint, rows: [HistoryChatMessage], live: String?, prose: String) -> String? {
        guard let answer = view.answer else { return nil }
        var later: String?
        var shown: String?
        if let live, live == answer || NativeAgentEngine.phoneMessageID(live) == answer { shown = prose }
        else {
            if live != nil, !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { later = prose }
            for row in rows.reversed() where row.role == "assistant" && row.row.savedSession == view.session {
                guard let id = row.savedMessageID, row.facts["byPerson"] != .bool(true),
                      row.facts["mechanicalKind"] == nil, !row.content.isEmpty,
                      MessageAttribution.recorded(in: row.facts)?.speaker == .myself || row.facts["attribution"] == nil else { continue }
                if id == answer || NativeAgentEngine.phoneMessageID(id) == answer {
                    shown = row.content
                    break
                }
                if later == nil { later = row.content }
            }
        }
        guard let shown else { return nil }
        let bytes = shown.utf8
        guard let prefix = visiblePrefix(of: shown, in: view) else { return nil }
        guard later != nil || bytes.dropFirst(prefix.utf8.count).contains(where: { $0 > 32 }) else { return nil }
        let crossing = "The user's message crossed my answer."
        guard let from = view.revision?.from,
              let visible = String(bytes: prefix.utf8.dropFirst(from), encoding: .utf8),
              !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              TurnSecretRedactor.redactText(shown) == shown,
              later.map({ TurnSecretRedactor.redactText($0) == $0 }) != false else { return crossing }
        return "When the user sent this, their screen showed " + quote(visible) + ". More of my words followed."
    }

    static func visiblePrefix(of shown: String, in view: MessageViewpoint) -> String? {
        guard let revision = view.revision else { return shown }
        guard revision.bytes >= 0, revision.bytes <= shown.utf8.count,
              let verified = String(bytes: shown.utf8.prefix(revision.bytes), encoding: .utf8),
              SHA256Hex.of(utf8: verified) == revision.digest else { return nil }
        return verified
    }

    private static func quote(_ words: String) -> String {
        let text = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let tail = (text.count > 96 ? "…" : "") + String(text.suffix(96))
        return (try? JSONValue.string(tail).serialize(pretty: false)) ?? "…"
    }

    private static func changed(_ session: String) {
        NotificationCenter.default.post(ChatTranscriptDidChange(sessionID: session), subject: session as NSString)
    }
}
