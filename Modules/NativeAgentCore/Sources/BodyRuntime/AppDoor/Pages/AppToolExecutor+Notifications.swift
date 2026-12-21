import SenseCore
import PersistenceCore
import Foundation
import NativeAgentCore
import MindCore
import DeskCore
// Blueprint: | `AppToolExecutor+Notifications.swift` | Notification and chat post effects and receipts |

extension AppToolExecutor {
    public static func defaultMobileNotificationSender(
        _ note: NotificationDefaults.Note, userInfo: [String: String], router: AttentionRouter, turn: Turn
    ) async throws -> AttentionOutcome {
            let matter = Matter(id: "mobile_notify:" + UUID().uuidString.lowercased(), form: .words,
                from: userInfo["source"] ?? "mobile_notify", title: note.title, subtitle: note.subtitle, summary: note.message,
                open: turn.verifiedSessionID.map { "chat:" + $0 })
            return try await router.tell(matter, reach: .pinned(.phone, from: nil), turn: turn)
    }


    func runMacNotify(input: [String: JSONValue], surface: String, turn: Turn) async throws -> JSONValue {
        let note = try NotificationDefaults.parseInput(input, toolName: "mac.notify")
        let result = try await macNotificationSender(note, turn)
        var obj = result.deliveryFields()
        obj.merge(Self.notificationEcho(note)) { _, new in new }
        obj.merge(["tool": .string("mac.notify"), "surface": .string(surface)]) { _, new in new }
        return .object(obj)
    }

    public static func mobileNotify(input: [String: JSONValue], surface: String, toolName: String, turn: Turn,
        sender: (NotificationDefaults.Note, [String: String], Turn) async throws -> AttentionOutcome
    ) async throws -> JSONValue {
        let input = input.filter { $0.value != .string("") }
        let note = try NotificationDefaults.parseInput(input, toolName: toolName)
        let screen = input["screen"]?.scalarText ?? "inbox"
        let source = input["source"]?.scalarText ?? "chat_tool"
        let urgency = input["urgency"]?.scalarText ?? "normal"
        var userInfo = [
            "screen": screen,
            "source": source,
            "urgency": urgency,
            "surface": surface,
        ]
        if screen == "chat",
           let sessionId = turn.verifiedSessionID?
            .trimmingCharacters(in: .whitespacesAndNewlines), !sessionId.isEmpty {
            userInfo["sessionId"] = sessionId
        }
        let outcome = try await sender(note, userInfo, turn)
        var obj = try outcome.phoneDeliveryFields()
        obj.merge(Self.notificationEcho(note)) { _, new in new }
        obj.merge([
            "tool": .string("mobile.notify"),
            "surface": .string(surface),
            "screen": .string(screen),
            "source": .string(source),
            "urgency": .string(urgency),
        ]) { _, new in new }
        return .object(obj)
    }

    public static func notificationEcho(_ note: NotificationDefaults.Note) -> [String: JSONValue] {
        var echo: [String: JSONValue] = [
            "title": .string(NativeAppSecretRedactor.redactText(note.title)),
            "messagePreview": .string(String(NativeAppSecretRedactor.redactText(note.message).prefix(200))),
        ]
        if let subtitle = note.subtitle { echo["subtitle"] = .string(NativeAppSecretRedactor.redactText(subtitle)) }
        return echo
    }

    @MainActor
    func namedChatPostDestination(_ input: [String: JSONValue]) throws -> String? {
        guard let named = input["session_id"]?.stringValue, !named.isEmpty else { return nil }
        let root = securityCenter.dataRoot
        let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: root.appendingPathComponent("chat/sessions.json"))
        let kinds = SessionConversation(rows: rows)
        guard rows.contains(where: { $0["id"]?.stringValue == named && $0["archived"] != .bool(true) }),
              kinds.kind(named)?.isPersonConversation == true, !kinds.isHelper(named) else {
            throw ToolFailureError("session_id names no open conversation with the user; chat.list lists them. Nothing was posted.",
                argumentPath: "args.session_id", effects: .none)
        }
        return named
    }

    @MainActor
    func runChatPost(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let root = securityCenter.dataRoot
        guard !turn.id.isEmpty else {
            throw ChatOrchestrationError.underlying("chat.post requires a current turn. Nothing was posted.")
        }
        let destination: String
        if let named = try namedChatPostDestination(input) { destination = named }
        else { destination = try await Self.personConversation(dataRoot: root) }
        let message = input["message"]?.scalarText ?? ""
        var carried: [MultimodalAttachment] = []
        if input["image"]?.trimmedString != nil || input["path"]?.trimmedString != nil {
            let admitted = await carriedImage(input: input, turn: turn)
            guard let file = admitted.file, let attachment = ChatGeneratedImageArtifacts.attachment(file) else {
                return admitted.refusal ?? Self.failure("not_an_image", "The image could not be carried. Nothing was posted.")
            }
            carried = [attachment]
        }
        let route = try await HumanConversationReader.read(sessionID: destination, dataRoot: root).route
        let telegram = try await HumanConversationReader.read(sessionID: destination, dataRoot: root, surface: "telegram").route
        let result = try await proactiveSpeechClient(root).speakProactively(
            content: message, caller: .reachOut,
            idempotencyKey: TurnRunner.proactiveSpeechIdempotencyKey(scope: "chat.post:" + turn.id,
                                                                     content: message + carried.map { "\n" + $0.id }.joined()),
            sessionId: destination, attachments: carried,
            turn: turn.with(\.envelope, route))
        let (session, run, duplicate) = switch result {
        case .posted(let id, let messageRun): (id, messageRun, false)
        case .duplicate(let id, let messageRun): (id, messageRun, true)
        }
        let matter = "chat.post:" + run
        var fields: [String: JSONValue] = ["status": .string("ok"), "effects": .string(duplicate ? "none" : "occurred"),
            "session_id": .string(session), "run_id": .string(run), "knock_id": .string(matter),
            "message_facts": MessageFacts.project(id: run, accepted: MessageFacts.evidence("conversation_transcript", run))]
        if duplicate { fields["duplicate"] = .bool(true) }
        if let image = carried.first { fields["carried"] = .string(image.name ?? image.id) }
        do {
            let knock: AttentionOutcome
            if duplicate {
                knock = try await attention().outcome(matter)
            } else {
                knock = try await attention().tell(Matter(id: matter, form: .words, from: "chat.post",
                    title: NotificationDefaults.agentDisplayName(dataRoot: root), summary: message,
                    open: "chat:" + session),
                    reach: .person(from: AttentionOrigin(replyRoute: (telegram ?? route)?.replyRoute, sessionId: session)), turn: turn)
            }
            fields["knock"] = .string(knock.deliveryProjection.rawValue)
            fields["destinations"] = .object(knock.destinationFields)
        } catch {
            fields["knock"] = .string(duplicate ? "unknown" : "failed")
            fields["knock_error"] = .string(error.localizedDescription)
        }
        return .object(fields)
    }

    static func personConversation(dataRoot root: URL) async throws -> String {
        if let current = ConversationAnchor.currentSessionId(dataRoot: root) { return current }
        let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: root.appendingPathComponent("chat/sessions.json"))
        let kinds = SessionConversation(rows: rows)
        let open = rows.compactMap { row -> (id: String, app: Bool)? in
            guard case .string(let id)? = row["id"], row["archived"] != .bool(true), kinds.kind(id)?.isPersonConversation == true,
                  !kinds.isHelper(id) else { return nil }
            return (id, row["sourceKey"]?.stringValue == "app")
        }
        let session: String
        if let main = open.first(where: \.app) ?? open.first {
            session = main.id
        } else {
            session = UUID().uuidString
            try await ChatSessionIndexFile.ensureSession(id: session, title: "New Chat", source: "app", sourceKey: "app", kind: .direct,
                                                        dataRoot: root, context: "chat.post")
        }
        let opened = try await ConversationAnchor.publish(sessionId: session, source: "app", conversationKind: .direct, dataRoot: root,
                                                         onlyWhenNone: true)
        if case .refused(.alreadyAnchored) = opened, let chosen = ConversationAnchor.currentSessionId(dataRoot: root) { return chosen }
        return session
    }
}
