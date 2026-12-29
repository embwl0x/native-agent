import MindCore
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatSessionCommands.swift` | Resolve and execute mounted chat-session commands |

extension ChatSession {
    var commandTitle: String { SessionConversation.commandTitle(title) }
}

public enum ChatSessionCommands {

    static let archivedDetail = "That conversation is archived. Choose an open one from chat.list."
    public static let agentOrigin = ChatMessageOrigin(surface: "chat", agent: "self", authored: .agent)

    @MainActor
    public static func run<Host: QuietChatSessionCommandPort>(
        verb: String, input: [String: JSONValue], reachesUser: Bool, appModel: Host, turn: Turn,
        scope: QuietChatSessionScope? = nil
    ) async throws -> JSONValue {
        let session: ChatSessionRef
        switch fence(verb: verb, input: input, reachesUser: reachesUser, appModel: appModel, turn: turn, scope: scope) {
        case .failure(let refusal): return refusal.json
        case .success(let found?): session = found
        case .success(nil):
            if verb == "new" { return try await newChat(title: JSONValue.trimmedStringOrEmpty(input["title"]), appModel: appModel) }
            if verb == "list" { return try await list(input, appModel: appModel, reach: turn.reach) }
            return try stopOthers(calling: JSONValue.trimmedStringOrEmpty(input["__session_id"]), reachesUser: reachesUser, appModel: appModel, scope: scope)
        }
        switch verb {
        case "rename":
            let title = JSONValue.trimmedStringOrEmpty(input["title"])
            guard !title.isEmpty else { return failure("missing_title", "Pass the new name in title.", session) }
            await appModel.renameChatSession(id: session.id, title: title)
            let now = appModel.chatCommandTranscripts.sessions.first { $0.id == session.id }
            guard let now, now.title == title else { return failure("rename_failed", "Renaming \(session.id) was not verified. \(appModel.statusForAgent)",
                session, effects: "unknown") }
            return try ok(ChatSessionRef(row: now), changed: session.title != title, "Renamed from \(session.title) to \(title).")
        case "pin":
            let was = appModel.quietPinnedChatSessionIDs.contains(session.id)
            guard await appModel.pinChatSessionForDetachedWindow(session.id) else {
                return failure("pin_failed", appModel.statusForAgent, session, effects: "unknown")
            }
            guard appModel.quietPinnedChatSessionIDs.contains(session.id) else {
                return failure("pin_failed", "Saving the pinned tab was not verified.", session, effects: "unknown")
            }
            return try ok(session, changed: !was, "\(session.title) is pinned as a tab.")
        case "unpin":
            switch await appModel.unpinQuietChatSession(session.id) {
            case true?:
                return try ok(session, changed: true, "\(session.title) is no longer a pinned tab.")
            case false?:
                return try ok(session, changed: false, "\(session.title) was not pinned.")
            case nil:
                return failure("unpin_failed", "Closing the pinned tab was not verified.", session, effects: "unknown")
            }
        case "clear":
            let result = await appModel.clearQuietChatMessages(sessionId: session.id)
            guard result.succeeded else { return failure("clear_failed", result.agentMessage, session, effects: "unknown") }
            BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: "chat.clear \(session.id)",
                                   sessionID: input["__session_id"]?.scalarText,
                                   dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot())
            return try ok(session, changed: true, "Every message in \(session.title) is gone for good.")
        case "archive":
            let result = await appModel.archiveQuietChat(sessionId: session.id)
            guard result.succeeded else { return failure("archive_failed", result.agentMessage, session, effects: "unknown") }
            return try ok(session, changed: true, "\(session.title) is archived.")
        case "stop":
            guard isRunning(session.id, appModel) else {
                return try stopped([], "\(session.title) has no reply running.")
            }
            appModel.stopChatStream(sessionId: session.id)
            return try stopped([session], "Stopped the reply in \(session.title).")
        case "regenerate":
            return try await regenerate(session, appModel: appModel, turn: turn)
        case "export":
            do {
                let messages = try await appModel.chatCommandTranscripts.loadMessages(sessionId: session.id, cached: true)
                let result = try await appModel.exportQuietChat(session: session.row, sessionId: session.id, messages: messages)
                let message = result.unavailableImages.isEmpty
                    ? "Exported \(session.title) as Markdown."
                    : "Exported \(session.title) as Markdown; some images were unavailable: \(result.unavailableImages.joined(separator: "; "))."
                return try ConversationExport(path: result.url.path, sessionID: session.id, title: session.title,
                                              unavailableImages: result.unavailableImages)
                    .answer(status: "ok", ["changed": .bool(true), "detail": .string(message)])
            } catch {
                return AppToolExecutor.ownedFailure(error, code: "chat_export_failed", owner: "conversation \(session.id)",
                    instruction: "Read this conversation and resolve the export error before exporting another copy.",
                    next: ["page": .string("chat"), "item": .string(session.id)], effects: .unknown)
            }
        default:
            return AppToolExecutor.failure("unknown_verb", "No chat_session verb is called that.")
        }
    }

    @MainActor
    public static func fence<Host: QuietChatSessionCommandPort>(
        verb: String, input: [String: JSONValue], reachesUser: Bool, appModel: Host, turn: Turn,
        scope: QuietChatSessionScope? = nil
    ) -> Result<ChatSessionRef?, Refusal> {
        if ["new", "list"].contains(verb) || (verb == "stop" && JSONValue.trimmedStringOrEmpty(input["session_id"]).lowercased() == "others") {
            return .success(nil)
        }
        let session: ChatSessionRef
        var requested = JSONValue.trimmedStringOrEmpty(input["session_id"])
        if verb == "archive", requested.isEmpty {
            guard let id = turn.verifiedSessionID, !id.isEmpty else {
                return .failure(Refusal(json: AppToolExecutor.failure("unknown_session",
                    "The calling conversation could not be verified. Pass session_id from chat.list.")))
            }
            requested = id
        }
        switch resolve(requested, appModel: appModel, turn: turn, scope: scope, archived: verb == "export") {
        case .success(let found): session = found
        case .failure(let refusal): return .failure(Refusal(json: refusal.json))
        }
        if !reachesUser, ["stop", "archive", "regenerate", "clear"].contains(verb) {
            guard let scope else {
                return .failure(Refusal(json: failure("window_scope_unavailable",
                    "The user's visible conversations have not been read. Nothing was interrupted.", session)))
            }
            if userIsIn(session.id, scope: scope) {
            return .failure(Refusal(json: failure(
                "owner_is_in_it",
                "The user is in \(session.title) (on screen or in its own window), and they did not start this turn. "
                + "Ask them first, or leave it to them.",
                session
            )))
            }
        }
        guard session.id == JSONValue.trimmedStringOrEmpty(input["__session_id"]) else { return .success(session) }
        if ["stop", "archive", "regenerate", "clear"].contains(verb) {
            return .failure(Refusal(json: ownTurn(verb, session)))
        }
        return .success(session)
    }

    @MainActor
    private static func list<Host: QuietChatSessionCommandPort>(_ input: [String: JSONValue], appModel: Host, reach: Reach) async throws -> JSONValue {
        let archived = input["archived"]?.scalarText?.lowercased() == "true"
        let pinned = Set(appModel.quietPinnedChatSessionIDs)
        let pinnedOnly: Bool? = if case .bool(let value)? = input["pinned"] { value } else { nil }
        var rows = appModel.chatCommandTranscripts.sessions
        if archived {
            do { rows = try await appModel.chatCommandTranscripts.listArchived() } catch {
                return AppToolExecutor.failure("list_failed", "The conversation list didn't read (\(error.localizedDescription)). Try again.")
            }
        }
        let query = input["query"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        rows = rows.filter { ($0.archived == true) == archived && (pinnedOnly == nil || pinned.contains($0.id) == pinnedOnly)
            && (query.isEmpty || $0.commandTitle.localizedCaseInsensitiveContains(query)) }
            .recentFirst()
        let offset = min(rows.count, max(0, input["offset"]?.scalarText.flatMap { Int($0) } ?? 0))
        let page = rows.dropFirst(offset).prefix(reach.rows(nil, usual: 20, most: 20))
        let next = offset + page.count
        let root = appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let day = await Task.detached { (try? AgentScreen.todayReading(dataRoot: root).conversations) ?? [] }.value
        let today = Dictionary(day.map { ($0.activity.session, $0.activity) }, uniquingKeysWith: { first, _ in first })
        let conversations = page.map { row in
            ConversationEntry(row, pinned: pinned.contains(row.id), running: isRunning(row.id, appModel),
                              today: today[row.id].map { AgentScreen.todayDetail($0, agents: nil) })
        }
        return try ConversationList(conversations: conversations, total: rows.count, offset: offset, nextOffset: next < rows.count ? next : nil)
            .answer(status: "ok")
    }

    @MainActor
    private static func newChat<Host: QuietChatSessionCommandPort>(title: String, appModel: Host) async throws -> JSONValue {
        let row: ChatSession
        do {
            row = try await appModel.chatSessionTransactions.create(store: appModel.chatCommandTranscripts,
                                                                  title: title.isEmpty ? nil : title)
            appModel.chatCommandTranscripts.setMessages([], for: row.id)
        } catch {
            return AppToolExecutor.failure("new_failed", "New chat failed: \(error.localizedDescription)", extra: ["effects": .string("unknown")])
        }
        let session = ChatSessionRef(row: row)
        return try ok(session, changed: true, "Started \(session.title), not shown: the user's screen stays where it is.")
    }

    @MainActor
    public static func userIsIn(_ sessionId: String, scope: QuietChatSessionScope) -> Bool {
        sessionId == scope.selectedSessionID || scope.detachedSessionIDs.contains(sessionId)
    }

    @MainActor
    private static func stopOthers<Host: QuietChatSessionCommandPort>(
        calling: String, reachesUser: Bool, appModel: Host, scope: QuietChatSessionScope?
    ) throws -> JSONValue {
        guard let scope else {
            return AppToolExecutor.failure("window_scope_unavailable", "The user's visible conversations have not been read. Nothing was stopped.")
        }
        let others = appModel.otherRunningChatSessionIDs.filter {
            $0 != calling && $0 != scope.selectedSessionID && (reachesUser || !scope.detachedSessionIDs.contains($0))
        }
        for id in others { appModel.stopChatStream(sessionId: id) }
        let sessions = appModel.chatCommandTranscripts.sessions.filter { others.contains($0.id) }.map(ChatSessionRef.init(row:))
        return try stopped(sessions, others.isEmpty
                ? "No other conversation had a reply running."
                : "Stopped \(others.count) running repl\(others.count == 1 ? "y" : "ies"), as Stop Others does. "
                    + (reachesUser ? "Yours and the one on screen were left alone."
                        : "Yours, the one on screen and any in its own window were left alone."))
    }

    private static func stopped(_ sessions: [ChatSessionRef], _ detail: String) throws -> JSONValue {
        try RepliesStopped(stopped: sessions.map { ConversationEntry(sessionID: $0.id, title: $0.title) })
            .answer(status: "ok", ["changed": .bool(!sessions.isEmpty), "detail": .string(detail)])
    }

    @MainActor
    private static func regenerate<Host: QuietChatSessionCommandPort>(_ session: ChatSessionRef, appModel: Host, turn: Turn) async throws -> JSONValue {
        if isRunning(session.id, appModel) {
            return failure("still_running", "\(session.title) is still replying. Stop it first (verb stop), or wait.", session)
        }
        let messages: [Host.Transcript.Message]
        do { messages = try await appModel.chatCommandTranscripts.loadMessages(sessionId: session.id, cached: true) }
        catch { return failure("transcript_unavailable", error.localizedDescription, session) }
        guard let last = messages.last(where: { $0.role == "assistant" }) else {
            return failure("nothing_to_regenerate", "\(session.title) has no reply to regenerate yet.", session)
        }
        if last.metadata?.providerRefusal == true {
            return failure("provider_refusal", "That reply was the provider refusing; Try again would not re-run it. "
                + "Pick another model (chat.model) and send the question again.", session)
        }
        guard let snapshot = MacChatRetrySnapshot.capture(
            target: last, messages: messages, sessionId: session.id,
            isSyntheticNotice: appModel.isQuietSyntheticNotice(last)
        ) else {
            return failure("not_retryable", "The last reply in \(session.title) is not one Try again can re-run.", session)
        }
        if let gate = ChatTurnFailure.retryNeedsConfirmation(for: last, in: messages) {
            return failure("needs_confirmation", gate.line() + " "
                + "Ask the user before starting it over, or send a message that continues from where it stopped.",
                session)
        }
        do { _ = try await CodexCompletionTranscriptEvidence.replay(snapshot.attachments, dataRoot: turn.dataRoot) }
        catch { return failure("needs_attachment", error.localizedDescription, session) }
        Task.detached { [appModel, last, turn] in await appModel.regenerateAssistantMessage(last, parent: turn) }
        return try ok(session, changed: true, "Regenerating the last reply in \(session.title); the new one replaces it there when done.")
    }

    @MainActor
    public static func isRunning<Host: QuietChatSessionCommandPort>(_ sessionId: String, _ appModel: Host) -> Bool {
        !sessionId.isEmpty && appModel.macChatTurns.lifecycleBySession[sessionId]?.replyTextSettled != true
            && (appModel.macChatTurns.busySessions.contains(sessionId) || appModel.macChatTurns.streamingSessions.contains(sessionId))
    }

    public struct ChatSessionRef {
        public let row: ChatSession
        public var id: String { row.id }
        public var title: String { row.commandTitle }
    }

    public struct Refusal: Error {
        public let json: JSONValue
    }

    public struct LookupFailure: Error {
        let reason: String
        let detail: String
        var requested: String?

        public var json: JSONValue {
            AppToolExecutor.failure(reason, detail, extra: requested.map { ["requested": JSONValue.string($0)] } ?? [:])
        }
    }

    @MainActor
    public static func resolve<Host: QuietChatSessionCommandPort>(
        _ raw: String, appModel: Host, turn: Turn?, scope: QuietChatSessionScope? = nil, archived: Bool = false
    ) -> Result<ChatSessionRef, LookupFailure> {
        let sessions = appModel.chatCommandTranscripts.sessions
        let asking = turn?.verifiedSessionID.flatMap { id in sessions.contains { $0.id == id } ? id : nil }
        let selected = scope.map(\.selectedSessionID) ?? appModel.activeChatSessionId
        let wanted = raw.isEmpty ? (asking ?? selected) : raw
        guard !wanted.isEmpty else {
            return .failure(LookupFailure(reason: "no_conversation", detail: "No conversation is on screen. Pass session_id; chat.list lists them."))
        }
        var row = sessions.first { $0.id == wanted }
        if row == nil {
            do {
                let root = appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                row = try ArchivedConversations.now(dataRoot: root).latest[wanted].map(ChatSession.init(row:))
                row?.archived = true
            } catch {
                return .failure(LookupFailure(reason: "archive_unreadable",
                    detail: "The archived conversations could not be read: \(error.localizedDescription)", requested: raw))
            }
        }
        guard let row else {
            return .failure(LookupFailure(reason: "unknown_session",
                detail: "No conversation has that id. chat.list lists them with their ids.", requested: raw))
        }
        guard archived || row.archived != true else {
            return .failure(LookupFailure(reason: "archived_session",
                detail: archivedDetail, requested: raw))
        }
        return .success(ChatSessionRef(row: row))
    }

    private static func ok(_ session: ChatSessionRef, changed: Bool, _ detail: String) throws -> JSONValue {
        try ConversationEntry(sessionID: session.id, title: session.title)
            .answer(status: "ok", ["changed": .bool(changed), "detail": .string(detail)])
    }

    private static func failure(_ reason: String, _ detail: String, _ session: ChatSessionRef, effects: String = "none") -> JSONValue {
        var extra: [String: JSONValue] = ["session_id": .string(session.id), "title": .string(session.title), "effects": .string(effects)]
        if effects == "unknown" {
            extra["remedy"] = Repair.reconcile(
                instruction: "Read this conversation's current state and resolve the reported cause before another change.",
                nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("chat"), "item": .string(session.id)])]))
        }
        return AppToolExecutor.failure(reason, detail, extra: extra)
    }

    private static func ownTurn(_ verb: String, _ session: ChatSessionRef) -> JSONValue {
        failure(
            "own_conversation",
            "\(session.title) is the conversation you are replying in, and \(verb) there would cut off or wait on "
            + "this very turn. Finish this reply instead; the verb works on your other conversations.",
            session
        )
    }

}
