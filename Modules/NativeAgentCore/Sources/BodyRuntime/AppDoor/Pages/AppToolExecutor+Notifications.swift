import SenseCore
import PersistenceCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import MindCore
import DeskCore
// Blueprint: | `AppToolExecutor+Notifications.swift` | Notification and chat post effects and receipts; a post's file stands after its words and goes with them to every door |

extension AppToolExecutor {
    public static func defaultMobileNotificationSender(
        _ note: NotificationDefaults.Note, userInfo: [String: String], router: AttentionRouter, turn: Turn
    ) async throws -> AttentionOutcome {
            let matter = Matter(id: "mobile_notify:" + UUID().uuidString.lowercased(), form: .words,
                from: userInfo["source"] ?? "mobile_notify", title: note.title, subtitle: note.subtitle, summary: note.message,
                open: SessionConversation.personLink(turn.verifiedSessionID, dataRoot: turn.dataRoot), requested: Unasked.requested("notify.phone", in: turn))
            return try await router.tell(matter, reach: .pinned(.phone, from: nil), turn: turn)
    }


    func runMacNotify(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let note = try NotificationDefaults.parseInput(input, toolName: "mac.notify")
        return .object(try await macNotificationSender(note, turn).deliveryFields())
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
        return .object(try await sender(note, userInfo, turn).phoneDeliveryFields())
    }

    @MainActor
    func namedChatPostDestination(_ input: [String: JSONValue]) throws -> String? {
        guard let named = input["session_id"]?.stringValue, !named.isEmpty else { return nil }
        let root = securityCenter.dataRoot
        let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: DataRootPaths.chatSessionIndex(in: root))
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
        let named = try namedChatPostDestination(input)
        let message = input["message"]?.scalarText ?? ""
        var carried: [MultimodalAttachment] = [], carriedKey: String?, left: [String] = []
        if ["image", "path", "ref"].contains(where: { input[$0]?.trimmedString != nil }) {
            let admitted = await self.carried(input: input, turn: turn)
            guard var attachment = admitted.attachment else {
                return admitted.refusal ?? Self.failure("not_carried", "The file could not be carried. Nothing was posted.")
            }
            attachment.wordsBefore = TranscriptPlace.written(message)
            (carried, carriedKey, left) = ([attachment], admitted.key, admitted.left)
        }
        let requested = Unasked.requested("chat.post", in: turn)
        let key = TurnRunner.proactiveSpeechIdempotencyKey(scope: "chat.post:" + turn.id,
            content: message + (carriedKey.map { "\n" + $0 } ?? ""))
        let quietID = AttentionRouter.chatPost + key
        let notice = try Unasked.notice(at: root, requested: requested)
        let existing = try await ForPerson.at(root).matter(quietID)
        let behind = Self.leftBehind(left)
        if existing != nil || !notice.speaks {
            if existing == nil {
                let note = Matter(id: quietID, form: .words, from: "chat.post", title: NotificationDefaults.agentDisplayName(dataRoot: root),
                    summary: message, artifacts: carried.compactMap(\.path).map(CarriedFile.carried))
                try await ForPerson.at(root).tell(note, doors: Door.person(thread: nil), steeredBy: turn.steeringStamp(), decided: notice)
            }
            var receipt: [String: JSONValue] = ["status": .string("inbox"), "effects": .string(existing == nil ? "occurred" : "none"),
                                                "id": .string(quietID), "posted": .bool(false)]
            if let behind {
                receipt["left_out"] = .array(behind.named.map(JSONValue.string))
                receipt["detail"] = .string(behind.words)
            }
            return .object(receipt)
        }
        let destination: String
        if let named { destination = named }
        else { destination = try await Self.personConversation(dataRoot: root) }
        let route = try await HumanConversationReader.read(sessionID: destination, dataRoot: root).route
        let telegram = try await HumanConversationReader.read(sessionID: destination, dataRoot: root, surface: "telegram").route
        let result: ProactiveSpeechOutcome
        do {
            result = try await proactiveSpeechClient(root).speakProactively(
                content: message, caller: .reachOut, idempotencyKey: key,
                sessionId: destination, attachments: carried,
                meeting: requested && turn[Unasked.Scheduled.self] != nil ? nil : turn,
                turn: turn.with(\.envelope, route))
        } catch let crossed as TurnRunner.CrossedPost {
            return .object(["status": .string("skipped"), "execution": .string("not_run"), "effects": .string("none"), "posted": .bool(false),
                            "session_id": .string(destination), "said": .array(crossed.words.map(JSONValue.string)),
                            "detail": .string("Nothing was sent. Read what was just said here. Send the same or changed words again now to post them, or leave it there.")])
        }
        let (session, run, messageID, duplicate) = switch result {
        case .posted(let id, let messageRun, let saved): (id, messageRun, saved, false)
        case .duplicate(let id, let messageRun, let saved): (id, messageRun, saved, true)
        }
        let matter = AttentionRouter.chatPost + run
        var posted = ChatPosted(sessionID: session, runID: run, messageID: messageID, carried: carried.first.map { $0.name ?? $0.id }, leftOut: behind?.named, knockID: matter,
                                duplicate: duplicate ? true : nil, detail: behind?.words,
                                messageFacts: MessageFacts.project(id: run, accepted: MessageFacts.evidence("conversation_transcript", run)))
        var effects = duplicate ? "none" : "occurred"
        do {
            let knock: AttentionOutcome
            if duplicate, try await ForPerson.at(root).matter(matter) != nil {
                knock = try await attention().outcome(matter)
            } else {
                var evidence = [Experience.Ref(source: Matter.messages(session), id: messageID)]
                if requested, turn[Unasked.Scheduled.self] != nil { evidence.append(.init(source: Unasked.Scheduled.evidence, id: turn.id)) }
                let note = Matter(id: matter, form: .words, from: "chat.post", title: NotificationDefaults.agentDisplayName(dataRoot: root),
                                  summary: message, open: "chat:" + session, evidence: evidence,
                                  artifacts: carried.compactMap(\.path).map(CarriedFile.carried), requested: requested)
                let reach = AttentionRouter.Reach.person(from: AttentionOrigin(replyRoute: (telegram ?? route)?.replyRoute, sessionId: session))
                let steeredBy = turn.steeringStamp()
                try await settle { _ = try await ForPerson.at(root).tell(note, doors: AttentionRouter.doors(reach), steeredBy: steeredBy, decided: notice) }
                knock = try await attention().tell(note, reach: reach, turn: turn)
                effects = "occurred"
            }
            posted.knock = knock.knockWords
            posted.destinations = knock.destinationFields.compactMapValues(\.stringValue)
        } catch {
            posted.knock = duplicate ? "unknown" : "failed"
            posted.knockError = error.localizedDescription
        }
        return try posted.answer(status: "ok", ["effects": .string(effects)])
    }

    static func personConversation(dataRoot root: URL) async throws -> String {
        if let current = ConversationAnchor.currentSessionId(dataRoot: root) { return current }
        let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: DataRootPaths.chatSessionIndex(in: root))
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
            try await ChatSessionIndexFile.ensureSession(id: session, title: ChatSession.placeholderTitle, source: "app", sourceKey: "app", kind: .direct,
                                                        dataRoot: root)
        }
        let opened = try await ConversationAnchor.publish(sessionId: session, source: "app", conversationKind: .direct, dataRoot: root,
                                                         onlyWhenNone: true)
        if case .refused(.alreadyAnchored) = opened, let chosen = ConversationAnchor.currentSessionId(dataRoot: root) { return chosen }
        return session
    }
}
