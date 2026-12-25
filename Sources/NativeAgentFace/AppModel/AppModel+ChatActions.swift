import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+ChatActions.swift` | Chat acts, slash-command mutations with their usage checked first, and typed admission receipts naming the accepted turn; a send holding a preparing attachment is refused; the body owns execution and settlement |

@MainActor
extension AppModel {
    enum ChatTurnAcceptance: Equatable {
        case accepted(sessionId: String, turn: String?)
        case rejected(message: String)
    }

    func chatProtocolFailure(_ expected: String) -> WireFailure {
        WireFailure(code: "chat_reply_mismatch", message: "I did not return " + expected, cause: nil, effects: .unknown)
    }

    @discardableResult
    func performChatMutation(_ act: FaceAct, success: String) async -> Bool {
        do {
            let receipt = try await committedFaceAct(act)
            if let failure = receipt.publicationFailure { systemToasts.push(error: failure.localizedDescription) }
            else { statusText = success }
            return true
        } catch {
            setFailureStatus(error, action: success)
            systemToasts.push(error: statusText)
            return false
        }
    }

    func clearChatMessages(in session: String) {
        let cutoff = Date(), held = hands[session].reserve()
        inSendOrder(in: session) { [self] in
            if await performChatMutation(.clearConversation(session: session), success: "Chat messages cleared") {
                held?.went()
                chatLastCounted[session] = nil
                forgetSpoken(session, before: cutoff)
            } else { held?.refused() }
        }
    }

    func archiveChat(_ session: String) async throws {
        guard case .result(.bool(let changed)) = try await checkedFaceAct(.archiveConversation(session: session)) else {
            throw chatProtocolFailure("the archived conversation result.")
        }
        if changed, activeChatSessionId == session {
            arrive(at: "")
            startConversation()
        }
        statusText = changed ? "Chat archived" : "This chat was already out of the active list; nothing changed"
    }

    func startChatTurnForSession(
        _ text: String, attachments: [FaceAttachment] = [], sessionId: String
    ) async -> ChatTurnAcceptance {
        do {
            let opened = try await openedConversation(sessionId, by: chatPlaces[sessionId]?.opening)
            let accepted = try await submitChat(text, attachments: attachments, session: opened)
            return .accepted(sessionId: accepted.session, turn: accepted.turn)
        } catch {
            setFailureStatus(error, action: "send your message")
            return .rejected(message: error.localizedDescription)
        }
    }

    func openedConversation(_ asked: String, by opening: Task<String, Error>?) async throws -> String {
        guard let opening else { return asked }
        do { return try await opening.value }
        catch {
            throw WireFailure(code: "conversation_not_open", message: "The conversation it was sent from didn’t open: " + error.localizedDescription,
                              cause: nil, effects: .none)
        }
    }

    func submitChat(_ text: String, attachments: [FaceAttachment], session: String, whileSelected: Bool = false,
                    messageID: String? = nil, inHand: InHand? = nil,
                    cardShown: String? = nil) async throws -> (session: String, turn: String?) {
        if messageID == nil, let hold = attachmentHold(attachments) {
            throw WireFailure(code: "attachment_not_ready", message: hold, cause: nil, effects: .none)
        }
        let options = FaceSendOptions(hideUserBubble: false)
        let sending = attachments.map { file in
            var value = file
            if file.local != nil { value.local = .init(png: nil, items: nil) }
            return value
        }
        let reply = try await checkedFaceAct(.send(SendRequest(session: session, text: text, attachments: sending,
                                                        expectedSelection: whileSelected ? session : nil, options: options, messageID: messageID,
                                                        inHand: inHand, cardShown: cardShown)))
        let accepted = try acceptedConversation(reply)
        guard accepted == session, !accepted.isEmpty else { throw chatProtocolFailure("a send admission.") }
        return (accepted, acceptedTurn(reply))
    }

    static let slashMutations: Set<ChatSlashCommandRoute> = [.help, .new, .model, .think, .fast, .persona, .remember, .note, .scratch]

    static func slashUsage(_ route: ChatSlashCommandRoute, argument: String) -> String? {
        switch route {
        case _ where !argument.isEmpty && ChatSlashCommandRegistry.all.contains(where: { $0.route == route && $0.placeholder.isEmpty }):
            "/" + route.rawValue + " takes no arguments"
        case .think where argument.isEmpty: "Usage: /think <level>"
        case .fast where !["on", "off"].contains(argument.lowercased()): "Usage: /fast <on|off>"
        case .remember where argument.isEmpty, .note where argument.isEmpty: "/" + route.rawValue + " requires some text"
        case .scratch where argument.split(maxSplits: 1, whereSeparator: \.isWhitespace).count < 2: "Usage: /scratch <key> <value>"
        default: nil
        }
    }

    func performSlashMutation(_ route: ChatSlashCommandRoute, argument: String, session: String) async throws -> String? {
        switch route {
        case .help:
            try await checkedFaceAct(.appendSlashHelp(session: session)).checkedAcknowledgement()
            return nil
        case .new:
            startConversation()
            return nil
        case .model, .think, .fast: return try await performSlashBrain(route, argument: argument, session: session)
        case .persona:
            let name = argument.trimmingCharacters(in: .whitespacesAndNewlines)
            let reply = try await checkedFaceAct(.setPreference(key: "chatPersona", value: .string(name)))
            if name.isEmpty {
                guard case .string(let text) = try reply.checkedValue() else { throw chatProtocolFailure("the available personas.") }
                return text
            }
            _ = try reply.checkedCommit()
            return "My persona is now " + name + " in all conversations."
        case .remember, .note:
            let act: FaceAct = route == .remember ? .remember(text: argument) : .commitNote(text: argument)
            try await checkedFaceAct(act).checkedAcknowledgement()
            return route == .remember ? "Memory saved" : "Note committed"
        case .scratch:
            let parts = argument.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let result = try await checkedFaceAct(.writeScratch(session: session, key: String(parts[0]), value: String(parts[1]))).checkedValue()
            guard case .string(let text) = result else { throw chatProtocolFailure("the scratch writer's result.") }
            return text
        default: throw chatProtocolFailure("a supported slash mutation.")
        }
    }

    private func acceptedTurn(_ reply: FaceActReply) -> String? {
        switch reply {
        case .accepted(_, let turn, _): return turn
        case .committed(let receipt):
            guard case .object(let fields) = receipt.value, case .string(let turn)? = fields["turn"] else { return nil }
            return turn
        default: return nil
        }
    }

    func acceptedConversation(_ reply: FaceActReply) throws -> String {
        switch reply {
        case .accepted(let session, _, _) where !session.isEmpty: return session
        case .committed(let receipt):
            guard case .object(let fields) = receipt.value, case .string(let session)? = fields["session"],
                  !session.isEmpty, receipt.identities == [session] else { throw chatProtocolFailure("an admitted conversation identity.") }
            if let failure = receipt.publicationFailure { setFailureStatus(failure, action: "share the accepted conversation") }
            return session
        default: throw chatProtocolFailure("an admitted conversation identity.")
        }
    }
}
