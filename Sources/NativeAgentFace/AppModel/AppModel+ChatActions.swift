import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+ChatActions.swift` | Chat acts, slash-command mutations (the draft clears at once and comes back with the reason if refused) and typed admission receipts naming the accepted turn; a send holding a preparing attachment is refused; the body owns execution and settlement |

struct AppMutationResult: Equatable, Sendable {
    let succeeded: Bool
    let userMessage: String
    static func success(_ message: String) -> Self { Self(succeeded: true, userMessage: message) }
    static func failure(_ message: String) -> Self {
        Self(succeeded: false, userMessage: message)
    }
}

@MainActor
extension AppModel {
    enum ChatTurnAcceptance: Equatable {
        case accepted(sessionId: String, turn: String?)
        case rejected(message: String)
    }

    func chatAct(_ act: FaceAct) async throws -> FaceActReply {
        let reply = try await client.act(act)
        switch reply {
        case .refused(let failure), .failed(let failure): throw failure
        default: return reply
        }
    }

    func chatProtocolFailure(_ expected: String) -> WireFailure {
        WireFailure(code: "chat_reply_mismatch", message: "I did not return " + expected, cause: nil, effects: .unknown)
    }

    @discardableResult
    func performChatMutation(_ act: FaceAct, success: String) async -> AppMutationResult {
        do {
            let reply = try await chatAct(act)
            let issue: WireFailure?
            switch (act, reply) {
            case (_, .committed(let receipt)): issue = receipt.publicationFailure
            case (.pinConversation, .result(.object(let fields))), (.unpinConversation, .result(.object(let fields))):
                guard case .bool? = fields["changed"] else { throw chatProtocolFailure("the saved pin result.") }
                if fields["shared"] == .bool(false) {
                    issue = WireFailure(code: "pin_publication_failed", message: "The pin was saved, but it could not be shared.",
                                        cause: nil, effects: .known)
                } else { issue = nil }
            default: throw chatProtocolFailure("the completed operation's result.")
            }
            if let failure = issue {
                setFailureStatus(failure, action: success)
                return .failure(failure.message)
            }
            statusText = success
            return .success(success)
        } catch {
            setFailureStatus(error, action: success)
            return .failure(statusText)
        }
    }

    @discardableResult
    func clearActiveChatMessages(sessionId: String? = nil) async -> AppMutationResult {
        let session = sessionId ?? activeChatSessionId
        let result = await performChatMutation(.clearConversation(session: session), success: "Chat messages cleared")
        if result.succeeded { forgetSpoken(session, before: Date()) } else { systemToasts.push(error: statusText) }
        return result
    }

    @discardableResult
    func archiveActiveChat() async -> AppMutationResult {
        let session = activeChatSessionId
        let selection = chatSelectionGeneration
        do {
            guard case .result(.bool(let changed)) = try await chatAct(.archiveConversation(session: session)) else {
                throw chatProtocolFailure("the archived conversation result.")
            }
            if changed, activeChatSessionId == session, chatSelectionGeneration == selection {
                chatSelection.write { commitChatSessionSelection("") }
                await newChatSession()
                guard !activeChatSessionId.isEmpty else { return .failure(statusText) }
            }
            statusText = changed ? "Chat archived" : "This chat was already out of the active list; nothing changed"
            return .success(statusText)
        } catch {
            setFailureStatus(error, action: "archive this chat")
            return .failure(statusText)
        }
    }

    func startActiveChatTurn(
        _ text: String, attachments: [FaceAttachment] = [], expectedSessionId: String? = nil, awaitAdmission: Bool = false
    ) async -> ChatTurnAcceptance {
        await submitChat(text, attachments: attachments, session: activeChatSessionId,
                         expectedSelection: expectedSessionId ?? activeChatSessionId, hideUserBubble: false, awaitAdmission: awaitAdmission)
    }

    func startChatTurnForSession(
        _ text: String, attachments: [FaceAttachment] = [], sessionId: String, messageID: String? = nil
    ) async -> ChatTurnAcceptance {
        await submitChat(text, attachments: attachments, session: sessionId, expectedSelection: nil, hideUserBubble: false,
                         messageID: messageID)
    }

    private func submitChat(_ text: String, attachments: [FaceAttachment], session: String, expectedSelection: String?,
                            hideUserBubble: Bool, awaitAdmission: Bool = false, messageID: String? = nil) async -> ChatTurnAcceptance {
        do {
            if let held = attachments.first(where: \.isPreparing) {
                if chatAttachmentFailures[held.id] != nil {
                    throw WireFailure(code: "attachment_failed", message: held.name + " could not be attached, so nothing was sent. Remove it and send again.",
                                      cause: nil, effects: .none)
                }
                throw WireFailure(code: "attachment_preparing", message: held.name + " is still being prepared, so nothing was sent. Send again once it is ready.",
                                  cause: nil, effects: .none)
            }
            var options = FaceSendOptions(hideUserBubble: hideUserBubble)
            if awaitAdmission { options.awaitsAdmission = true }
            let request = SendRequest(session: session, text: text, attachments: attachments, expectedSelection: expectedSelection,
                                      options: options, messageID: messageID)
            let reply = try await chatAct(.send(request))
            let acceptedSession = try acceptedConversation(reply)
            guard acceptedSession == session, !acceptedSession.isEmpty else {
                throw chatProtocolFailure("a send admission.")
            }
            return .accepted(sessionId: acceptedSession, turn: acceptedTurn(reply))
        } catch {
            setFailureStatus(error, action: "send your message")
            return .rejected(message: error.localizedDescription)
        }
    }

    static let slashMutations: Set<ChatSlashCommandRoute> = [.help, .new, .model, .think, .fast, .persona, .remember, .note, .scratch]

    func performSlashMutation(_ route: ChatSlashCommandRoute, argument: String, session: String, sent: String, editedAt: Date,
                              toast: (String) -> Void) async {
        clearChatDraftAfterSend(sent, sessionId: session, editedAt: editedAt)
        var refusal: String?
        do {
            switch route {
            case .help:
                try await chatAct(.appendSlashHelp(session: session)).checkedAcknowledgement()
            case .new:
                _ = try await createFaceConversation()
            case .model, .think, .fast:
                toast(try await performSlashBrain(route, argument: argument, session: session))
            case .persona:
                guard !argument.isEmpty else { refusal = "Usage: /persona <name>"; break }
                _ = try await chatAct(.setPreference(key: "chatPersona", value: .string(argument))).checkedCommit()
                toast("Persona selected: " + argument)
            case .remember, .note:
                guard !argument.isEmpty else { refusal = "/" + route.rawValue + " requires some text"; break }
                let act: FaceAct = route == .remember ? .remember(text: argument) : .commitNote(text: argument)
                try await chatAct(act).checkedAcknowledgement()
                toast(route == .remember ? "Memory saved" : "Note committed")
            case .scratch:
                let parts = argument.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard let key = parts.first, let value = parts.dropFirst().first else { refusal = "Usage: /scratch <key> <value>"; break }
                let result = try await chatAct(.writeScratch(session: session, key: String(key), value: String(value))).checkedValue()
                guard case .string(let text) = result else { throw chatProtocolFailure("the scratch writer's result.") }
                toast(text)
            default: throw chatProtocolFailure("a supported slash mutation.")
            }
        } catch { refusal = error.localizedDescription }
        guard let refusal else { return }
        let draft = composerDraft(for: session)
        draft.edit(draft.text.isEmpty ? sent : sent + "\n" + draft.text)
        toast(refusal)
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
