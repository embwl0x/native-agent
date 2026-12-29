import Foundation
import Synchronization
import NativeAgentShared
import NativeAgentCore
import MindCore
import MacNerves
import PersistenceCore
import DeskCore
import SenseCore
import ProviderRouting
// Blueprint: | `ICloudIncomingTurnForwarder.swift` | Signed phone turn admission, handoff control, session and attachment preparation. |

public struct ICloudIncomingTurnForwarder: Sendable {
    let sync: DeviceSync
    let port: any ICloudIncomingTurnPort

    public init(sync: DeviceSync, port: any ICloudIncomingTurnPort) {
        self.sync = sync
        self.port = port
    }

    static func iCloudChatFileAccess(from remoteMetadata: [String: String]) throws -> String {
        guard let raw = remoteMetadata["fileAccess"] else {
            throw ToolFailureError("The phone's request has no fileAccess; no file access was inferred.",
                argumentPath: "request.fileAccess",
                accepted: ICloudChatFileAccessPolicy.acceptedIDs.sorted().joined(separator: ", "), effects: .none)
        }
        guard let mode = ICloudChatFileAccessPolicy.Mode(raw) else {
            throw ToolFailureError("The phone's fileAccess request is unrecognized; no file access was inferred.",
                argumentPath: "request.fileAccess",
                accepted: ICloudChatFileAccessPolicy.acceptedIDs.sorted().joined(separator: ", "), effects: .none)
        }
        return mode.rawValue
    }

    static func needsInteractionEnvelope(kind: String, target: String, reason: String) -> String? {
        let needs: [String: String] = ["kind": kind, "target": target, "reason": reason]
        let envelope: [String: Any] = ["status": "needs_input", "needs": needs]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope),
              let json = String(data: data, encoding: .utf8), json.count <= 900 else { return nil }
        return json
    }

    static func words(of message: BridgeMessage) -> String {
        isOthers(message) ? "Shared from my iPhone." : message.text
    }

    private static func isOthers(_ message: BridgeMessage) -> Bool {
        (message.handed != nil || message.isShare) && message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @concurrent
    private static func beside(_ message: BridgeMessage, pictures: [NativeAgentShared.MultimodalAttachment]) async -> String? {
        let unsure = message.metadata?[Turn.unsureKey].map {
            "[The user said this aloud. Speech recognition on the iPhone heard it]\n\($0.prefix(4_000))"
        }
        let taken = pictures.enumerated().compactMap { index, picture in
            Data(base64Encoded: picture.base64).flatMap(PictureTaken.init(_:)).map { "Picture \(index + 1) of \(pictures.count) was \($0.line)." }
        }
        let lines = [unsure].compactMap { $0 } + taken
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    @MainActor
    public func forwardToSwiftRuntime(_ msg: BridgeMessage, route: ICloudPhoneRoute) async -> Bool {
        let receivedAt = Date()
        let phone = ICloudPhoneCall(msg: msg, route: route)
        let input: PhoneInput
        switch await receive(phone) {
        case .ended(let handled): return handled
        case .ready(let ready): input = ready
        }
        let resolvedSessionID = input.session
        let turnID = TurnTraceContext.mintTurnId()
        let request = Self.request(phone, input)
        let admittedTurn: Turn
        do { admittedTurn = try TurnAdmission.registerStop(request.turn(dataRoot: sync.dataRoot, id: turnID), sessionID: resolvedSessionID) }
        catch {
            nativeLog("[iCloudBridge] turn could not be registered: %@", error.localizedDescription)
            return false
        }
        defer { TurnAdmission.releaseStop(admittedTurn) }
        TurnTraceBus.fire(TurnTraceEvent(turnId: turnID, ts: receivedAt, kind: "phone.pickup",
            sessionId: resolvedSessionID, surface: "ios", payload: .object([
                "messageId": .string(msg.id),
                "sentAt": .string(NativeTimestampFormat.fractionalZulu(msg.timestamp)),
                "pickupMs": .double(receivedAt.timeIntervalSince(msg.timestamp) * 1_000)
            ]), turn: admittedTurn))
        do {
            try await iCloudBridge.bindReplySession(msg, sessionID: resolvedSessionID, dataRoot: sync.dataRoot)
            if try ChatCancelFlag.isStopped(dataRoot: sync.dataRoot, sessionId: resolvedSessionID, runId: msg.id) {
                return await sync.bridge.sendTerminalWithoutSavedReply("Stopped.", kind: "cancelled", to: msg,
                    sessionID: resolvedSessionID, route: route)
            }
        } catch {
            nativeLog("[iCloudBridge] reply session could not be retained: %@", error.localizedDescription)
            return false
        }

        let receivedAtHandoffGeneration = port.controlHandoffGeneration(sessionID: resolvedSessionID)

        var turn = admittedTurn.with(\.rows.viewpoint, request.suppressUserAppend ? nil : MessageViewpoint.sent(in: msg.metadata ?? [:], session: resolvedSessionID))
        turn[ICloudPhoneRoute.Sender.self] = route.device
        if input.isControlHandoff {
            return await answerControlHandoff(phone, resolvedSessionID: resolvedSessionID,
                admittedTurn: turn.with(\.rows.pinnedUserMessageID, UUID(uuidString: msg.id) == nil ? nil : msg.id))
        }

        return await answer(phone, input, turn, turnID: turnID, suppressUserAppend: request.suppressUserAppend,
                            receivedAtHandoffGeneration: receivedAtHandoffGeneration)
    }

    private struct PhoneInput {
        let session: String
        let attachments: [NativeAgentShared.MultimodalAttachment]
        let access: String
        let isControlHandoff: Bool
        var retry: MacChatRetrySnapshot? = nil
    }

    private enum Pickup {
        case ready(PhoneInput)
        case ended(Bool)
    }

    @MainActor
    private func receive(_ phone: ICloudPhoneCall) async -> Pickup {
        let msg = phone.msg, remoteMetadata = msg.metadata ?? [:]
        let trimmedSessionID = msg.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSessionID: String
        if let trimmedSessionID, !trimmedSessionID.isEmpty {
            guard let safeSessionID = NativeAgentChatSessionID.normalizedPathComponent(trimmedSessionID) else {
                nativeLog("[iCloudBridge] dropping iOS msg %@: invalid sessionID %@", msg.id, trimmedSessionID)
                return .ended(await writeErrorReply(
                    "iPhone message rejected: invalid chat session id.",
                    sessionID: nil, to: phone
                ))
            }
            resolvedSessionID = safeSessionID
        } else {
            do {
                let root = sync.dataRoot
                resolvedSessionID = try await sync.storage.perform {
                    try iCloudBridge.readChat(msg.id, dataRoot: root).assistantSessionId ?? UUID().uuidString
                }
            } catch {
                nativeLog("[iCloudBridge] reply session could not be read: %@", error.localizedDescription)
                return .ended(false)
            }
        }
        do {
            guard try await sync.bridge.incomingVerifier.verifies(msg) else {
                nativeLog("[iCloudBridge] phone message %@ no longer matches the pairing", msg.id)
                return .ended(false)
            }
        } catch {
            nativeLog("[iCloudBridge] phone pairing unavailable: %@", error.localizedDescription)
            return .ended(false)
        }
        let incomingAttachments = (msg.attachments ?? []).map { attachment in
            var attachment = attachment
            attachment.path = nil
            attachment.made = nil
            return attachment
        }
        guard incomingAttachments.allSatisfy({ !$0.base64.isEmpty }) else {
            return .ended(await writeErrorReply("iPhone attachment rejected: no file bytes were sent. Attach the file again.", sessionID: resolvedSessionID, to: phone))
        }
        let chatFileAccess: String
        do { chatFileAccess = try Self.iCloudChatFileAccess(from: remoteMetadata) }
        catch { return .ended(await writeErrorReply(error.localizedDescription, sessionID: resolvedSessionID, to: phone)) }
        if remoteMetadata["suppressUserAppend"] == "true" || remoteMetadata["replacementAssistantMessageId"] != nil
            || remoteMetadata["replacementUserMessageId"] != nil {
            do {
                guard let intent = ICloudChatReplacementIntent.decode(remoteMetadata), trimmedSessionID == resolvedSessionID,
                      msg.handed == nil else { throw ChatOrchestrationError.underlying("This retry needs its chat and answer.") }
                let retry = try await MacChatRetrySnapshot.phone(intent, question: remoteMetadata["replacementUserMessageId"],
                                                                session: resolvedSessionID, root: sync.dataRoot)
                let files = try await CodexCompletionTranscriptEvidence.replay(retry.attachments, dataRoot: sync.dataRoot)
                return .ready(PhoneInput(session: resolvedSessionID, attachments: files, access: chatFileAccess,
                                         isControlHandoff: false, retry: retry))
            } catch {
                return .ended(await writeErrorReply(error.localizedDescription, sessionID: resolvedSessionID, to: phone))
            }
        }
        let isControlHandoff = UserMessageIntentSignals.isControlHandoff(msg.text)
        if isControlHandoff, trimmedSessionID?.isEmpty != false {
            return .ended(await writeErrorReply("Control handoff requires a signed message naming its chat session.", sessionID: nil, to: phone))
        }
        return .ready(PhoneInput(session: resolvedSessionID, attachments: incomingAttachments,
                                 access: chatFileAccess, isControlHandoff: isControlHandoff))
    }

    private static func request(_ phone: ICloudPhoneCall, _ input: PhoneInput) -> TurnRequest {
        let msg = phone.msg, route = phone.route, routeKey = route.routeKey
        let resolvedSessionID = input.session, chatFileAccess = input.access
        let replacementAssistantMessageID = input.retry?.assistantMessageId
        let suppressUserAppend = replacementAssistantMessageID != nil
        let replyRoute = ChatToolSessionContext.ReplyRoute(
            surface: "ios", sourceKey: routeKey,
            replyTo: route.replyTo, correlationId: msg.id)
        return TurnRequest(message: input.retry?.priorUserText ?? Self.words(of: msg), sessionID: resolvedSessionID, fileAccess: chatFileAccess,
            surface: "ios", suppressUserAppend: suppressUserAppend,
            envelope: TurnEnvelope(surface: "ios", commandSignatureVerified: true,
                deliveryRoute: replyRoute),
            verifiedSessionID: resolvedSessionID, replyRoute: replyRoute,
            origin: .some(input.retry?.priorUserOrigin),
            attribution: suppressUserAppend ? MessageAttribution(.unknown, relay: .init(surface: "ios"), evidence: .unknown) : nil,
            pinnedRunID: msg.id,
            replacementAssistantMessageID: .some(replacementAssistantMessageID))
    }

    @MainActor
    private func answer(_ phone: ICloudPhoneCall, _ input: PhoneInput, _ admittedTurn: Turn, turnID: String,
                        suppressUserAppend: Bool, receivedAtHandoffGeneration: Int) async -> Bool {
        let msg = phone.msg, route = phone.route, routeKey = route.routeKey
        let remoteMetadata = msg.metadata ?? [:], resolvedSessionID = input.session
        let incomingAttachments = input.attachments, chatFileAccess = input.access
        let takeover = suppressUserAppend ? nil : await MacWorkContinuation.admit(msg.text)

        if let answered = await preparePhoneSession(phone, resolvedSessionID: resolvedSessionID,
            receivedAtHandoffGeneration: receivedAtHandoffGeneration) {
            return answered
        }

        let replyMetadata = [
            "kind": "final",
            "transport": "icloud",
            "source": "mac",
            "replyTo": route.replyTo,
            "targetSourceKey": routeKey
        ]
        let chatClient = port.residentChatClient()
        var inHand: InHand?
        if !suppressUserAppend, let handed = msg.handed { inHand = await port.handed(handed, in: resolvedSessionID) }
        else if !suppressUserAppend, let held = InHand.sent(in: remoteMetadata) { inHand = await port.pointed(held, in: resolvedSessionID) }
        let heardTo = suppressUserAppend ? nil : HeardTo.sent(in: remoteMetadata)?.withoutSecrets
        let beside = suppressUserAppend ? nil : await Self.beside(msg, pictures: incomingAttachments.filter { $0.type == "image" })
        let turn = admittedTurn.with(\.rows.replacementUserMessageID, input.retry?.priorUserMessageId)
            .with(\.beside, beside).with(\.rows.inHand, inHand).with(\.rows.heardTo, heardTo).with(\.macContinuation, takeover)
            .with(\.rows.pinnedUserMessageID, suppressUserAppend || UUID(uuidString: msg.id) == nil ? nil : msg.id)
            .with(\.answerIsHeard, remoteMetadata[Turn.answerHeardKey] == "true")
        guard !supersededByControlHandoff(phone, resolvedSessionID, receivedAtHandoffGeneration) else {
            return await consumeSupersededMessage(phone, resolvedSessionID)
        }
        do {
            if try ChatCancelFlag.isStopped(dataRoot: sync.dataRoot, sessionId: resolvedSessionID, runId: msg.id) {
                return await sync.bridge.sendTerminalWithoutSavedReply("Stopped.", kind: "cancelled", to: msg,
                    sessionID: resolvedSessionID, route: route)
            }
        } catch {
            nativeLog("[iCloudBridge] phone Stop record could not be read: %@", error.localizedDescription)
            return false
        }
        let registered = ScopedWaiter()
        let streamTask = Task.detached(priority: .userInitiated) { () -> MacSyncEngine.ICloudChatOutcome in
            defer { registered.resume() }
            return await runPhoneTurn(phone, resolvedSessionID: resolvedSessionID, incomingAttachments: incomingAttachments,
                chatFileAccess: chatFileAccess, suppressUserAppend: suppressUserAppend,
                chatClient: chatClient, turn: turn, registered: registered)
        }
        let outcome = await sync.engine.followChat(streamTask, for: resolvedSessionID, message: msg, registered: registered)
        return await deliverPhoneOutcome(outcome, phone, resolvedSessionID: resolvedSessionID, turnID: turnID,
            turn: turn, replyMetadata: replyMetadata)
    }

    @MainActor
    private func answerControlHandoff(_ phone: ICloudPhoneCall, resolvedSessionID: String, admittedTurn: Turn) async -> Bool {
        let (msg, route, routeKey) = (phone.msg, phone.route, phone.route.routeKey)
        do {
            try await iCloudBridge.beginChat(msg, sessionID: resolvedSessionID, dataRoot: sync.dataRoot)
        } catch {
            nativeLog("[iCloudBridge] handoff dispatch was not claimed: %@", error.localizedDescription)
            return false
        }
        var handoffError: (any Error)?
        do {
            let reply = try await port.stopChatForControlHandoff(sessionID: resolvedSessionID, messageDate: msg.timestamp)
            try await port.residentChatClient().recordControlHandoff(
                message: msg.text, reply: reply, sessionId: resolvedSessionID, surface: "ios", runId: msg.id,
                turn: admittedTurn
            )
        } catch {
            handoffError = error
        }
        do {
            guard let response = try await TurnRunner.savedReply(
                dataRoot: sync.dataRoot, sessionId: resolvedSessionID, runId: msg.id) else {
                guard let handoffError else { return false }
                let detail = NativeAppSecretRedactor.redactedRemoteErrorDetail(handoffError.localizedDescription)
                return await writeErrorReply("Control handoff could not be confirmed: \(detail)", sessionID: resolvedSessionID, to: phone)
            }
            guard try await sync.bridge.recoverReply(response, route: AgentBridgeCompletionRoute(
                surface: "ios", sessionId: resolvedSessionID, sourceKey: routeKey, replyTo: route.replyTo, correlationId: msg.id),
                firstPublication: true) == .completed else { return false }
            await sync.relay.sendICloudReplyPushNotification(sessionID: resolvedSessionID,
                correlationID: msg.id, kind: "reply", messageID: ZoneName.answer(to: msg.id).uuidString)
            port.completed(sessionID: resolvedSessionID)
            return true
        } catch {
            nativeLog("[iCloudBridge] handoff reply publication remains owed: %@", error.localizedDescription)
            return false
        }
    }

    @MainActor
    private func supersededByControlHandoff(_ phone: ICloudPhoneCall, _ resolvedSessionID: String,
                                            _ receivedAtHandoffGeneration: Int) -> Bool {
        let msg = phone.msg
        return port.holdsMessageAfterControlHandoff(sessionID: resolvedSessionID,
            receivedAtGeneration: receivedAtHandoffGeneration, sentAt: msg.timestamp)
    }

    @MainActor
    private func consumeSupersededMessage(_ phone: ICloudPhoneCall, _ resolvedSessionID: String) async -> Bool {
        guard await sync.bridge.sendTerminalWithoutSavedReply("(cancelled)", kind: "cancelled", to: phone.msg,
            sessionID: resolvedSessionID, route: phone.route) else { return false }
        port.completed(sessionID: resolvedSessionID)
        return true
    }

    @MainActor
    private func preparePhoneSession(_ phone: ICloudPhoneCall, resolvedSessionID: String,
                                     receivedAtHandoffGeneration: Int) async -> Bool? {
        guard !supersededByControlHandoff(phone, resolvedSessionID, receivedAtHandoffGeneration) else {
            return await consumeSupersededMessage(phone, resolvedSessionID)
        }
        await port.awaitPendingChatStop(sessionID: resolvedSessionID)
        guard !supersededByControlHandoff(phone, resolvedSessionID, receivedAtHandoffGeneration) else {
            return await consumeSupersededMessage(phone, resolvedSessionID)
        }

        do {
            try await ensureChatSessionIndex(
                sessionID: resolvedSessionID,
                dataRoot: PersistenceCore.defaultDataRoot()
            )
        } catch {
            nativeLog("[iCloudBridge] ensureChatSessionIndex failed for %@: %@", resolvedSessionID, "\(error)")
            return await writeErrorReply(
                "Chat history is unavailable because its session index needs repair on the Mac.",
                sessionID: resolvedSessionID, to: phone
            )
        }

        let anchorRoot = PersistenceCore.defaultDataRoot()
        do {
            _ = try await ConversationAnchor.publish(
                sessionId: resolvedSessionID, source: "ios",
                conversationKind: try SessionConversation.checkedKind(resolvedSessionID, dataRoot: anchorRoot) ?? .unclassified,
                dataRoot: anchorRoot)
        } catch {
            nativeLog("[iCloudBridge] %@ was accepted, but its current-conversation anchor could not be published: %@", resolvedSessionID,
                      error.localizedDescription)
        }
        return nil
    }

    private func runPhoneTurn(
        _ phone: ICloudPhoneCall, resolvedSessionID: String, incomingAttachments: [NativeAgentShared.MultimodalAttachment],
        chatFileAccess: String, suppressUserAppend: Bool,
        chatClient: TurnRunner, turn: Turn, registered: ScopedWaiter
    ) async -> MacSyncEngine.ICloudChatOutcome {
        let msg = phone.msg
        let root = sync.dataRoot
        guard let words = turn.userText else {
            return .ran(.failure(ChatOrchestrationError.underlying("The phone turn is missing its input.")), partial: "")
        }
        do {
            let helper = try SessionConversation.checkedIsHelper(resolvedSessionID)
            let operation: (Turn) async throws -> MacSyncEngine.ICloudChatOutcome = { turn in
                do {
                    try await iCloudBridge.beginChat(msg, sessionID: resolvedSessionID, dataRoot: root)
                } catch let error as CancellationError {
                    throw error
                } catch {
                    nativeLog("[iCloudBridge] phone dispatch was not claimed: %@", error.localizedDescription)
                    return .undispatched
                }
                if suppressUserAppend {
                    registered.resume()
                    guard let id = turn.rows.replacementAssistantMessageID, let expected = turn.rows.replacementUserMessageID,
                          let read = try await chatClient.history.standing(resolvedSessionID).value?.replay,
                          read.question(before: id)?.savedMessageID == expected else {
                        throw ChatOrchestrationError.underlying("The conversation changed before I could answer again.")
                    }
                }
                return await TurnTraceContext.$turnId.withValue(turn.id) { () -> MacSyncEngine.ICloudChatOutcome in
                    if helper {
                        let written = Mutex("")
                        do {
                            let reply = try await port.helperReply(message: words, sessionID: resolvedSessionID,
                                attachments: incomingAttachments, fileAccess: chatFileAccess, progress: { event in
                                    if case .delta(let text) = event { written.withLock { $0 += text } }
                                }, turn: turn)
                            return .ran(.success(reply), partial: "")
                        } catch {
                            return .ran(.failure(error), partial: written.withLock { $0 })
                        }
                    }

                    let execution = chatClient.chatStreamExecution(
                        message: words, sessionId: resolvedSessionID, model: "", reasoningEffort: "",
                        fileAccess: chatFileAccess, attachments: incomingAttachments, persona: nil, surface: "ios",
                        suppressUserAppend: suppressUserAppend,
                        replacementAssistantMessageID: turn.rows.replacementAssistantMessageID,
                        replyRowID: suppressUserAppend ? nil : ZoneName.answer(to: msg.id).uuidString, turn: turn)
                    return await withTaskCancellationHandler {
                        var written = ""
                        do {
                            for try await event in execution.events {
                                if Task.isCancelled { break }
                                if case .delta(let text) = event { written += text }
                            }
                        } catch {
                            nativeLog("[iCloudBridge] phone stream ended with error for %@: %@", msg.id, error.localizedDescription)
                        }
                        return .ran(await execution.waitForProducerTermination(), partial: written)
                    } onCancel: { execution.cancel() }
                }
            }
            if suppressUserAppend {
                return try await TurnAdmission.shared.runAlone(dataRoot: root, sessionID: resolvedSessionID, turn: turn, operation: operation)
            }
            var arrival = TurnArrival(words: words, attachments: incomingAttachments, surface: "ios", row: .shown)
            arrival.needsOwnAnswer = msg.handed == nil && turn.rows.inHand != nil
            arrival.registered = registered
            let admitted = try await TurnAdmission.shared.run(dataRoot: root, sessionID: resolvedSessionID,
                arrival: arrival, runID: msg.id, waitForCapacity: true, turn: turn, operation: operation)
            switch admitted {
            case .ran(let outcome): return outcome
            case .steered(let steered): return .steered(readBy: steered.runID)
            }
        } catch {
            return .ran(.failure(error), partial: "")
        }
    }

    func ensureChatSessionIndex(sessionID: String, dataRoot root: URL) async throws {
        if let bot = try BotDefinitionStore(dataRoot: root).definition(forSession: sessionID) {
            _ = try await StandingBotContinuity.openSession(for: bot, dataRoot: root)
            return
        }
        let sessionsPath = DataRootPaths.chatSessionIndex(in: root)
        let nowISO = NativeTimestampFormat.fractionalZulu(Date())
        let entry: [String: JSONValue] = [
            "id": .string(sessionID),
            "title": .string(ChatSession.placeholderTitle),
            "createdAt": .string(nowISO),
            "updatedAt": .string(nowISO),
            "source": .string("ios"),
            "threadKind": .string(ChatThreadKind.direct.rawValue),
            "sourceKey": .string(try NativeAgentICloudBridgeConstants.mobileSourceKey),
            "archived": .bool(false),
            "messageCount": .int(0),
            ChatSessionIndexFile.transcriptGenerationKey: .int(0),
        ]
        try await DurableFiles.withFileLock(sessionsPath) {
            var sessions = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath)
            if sessions.contains(where: { row in
                guard case .string(let id)? = row["id"] else { return false }
                return id == sessionID
            }) { return }
            sessions.insert(entry, at: 0)
            try ChatSessionIndexFile.write(sessions, to: sessionsPath)
        }
    }
}
