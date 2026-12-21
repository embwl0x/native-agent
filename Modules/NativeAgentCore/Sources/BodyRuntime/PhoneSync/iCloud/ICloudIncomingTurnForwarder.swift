import Foundation
import CoreFoundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers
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

    private func signatureVerified(_ message: BridgeMessage) -> Bool {
        (try? PairingSecret.loadOrGenerateSecret())
            .map { message.verifySignature(secret: $0) } ?? false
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

    @MainActor
    public func forwardToSwiftRuntime(_ msg: BridgeMessage, route: ICloudPhoneRoute) async -> Bool {
        let receivedAt = Date()
        let remoteMetadata = msg.metadata ?? [:]
        let routeKey = route.routeKey
        let phone = ICloudPhoneCall(msg: msg, route: route, routeKey: routeKey)
        let trimmedSessionID = msg.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSessionID: String
        if let trimmedSessionID, !trimmedSessionID.isEmpty {
            guard let safeSessionID = NativeAgentChatSessionID.normalizedPathComponent(trimmedSessionID) else {
                nativeLog("[iCloudBridge] dropping iOS msg %@: invalid sessionID %@", msg.id, trimmedSessionID)
                return await writeErrorReply(
                    "iPhone message rejected: invalid chat session id.",
                    sessionID: nil, to: phone
                )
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
                return false
            }
        }
        let incomingAttachments = (msg.attachments ?? []).map { attachment in
            var attachment = attachment
            attachment.path = nil
            return attachment
        }
        guard incomingAttachments.allSatisfy({ !$0.base64.isEmpty }) else {
            return await writeErrorReply("iPhone attachment rejected: no file bytes were sent. Attach the file again.", sessionID: resolvedSessionID, to: phone)
        }
        let chatFileAccess: String
        do { chatFileAccess = try Self.iCloudChatFileAccess(from: remoteMetadata) }
        catch { return await writeErrorReply(error.localizedDescription, sessionID: resolvedSessionID, to: phone) }
        let isControlHandoff = UserMessageIntentSignals.isControlHandoff(msg.text)
        if isControlHandoff, trimmedSessionID?.isEmpty != false || !signatureVerified(msg) {
            return await writeErrorReply("Control handoff requires a signed message naming its chat session.", sessionID: nil, to: phone)
        }
        let turnID = TurnTraceContext.mintTurnId()
        let replacementAssistantMessageID = ICloudChatReplacementIntent
            .decode(remoteMetadata)?.assistantMessageID
        let suppressUserAppend = replacementAssistantMessageID != nil
        let replyRoute = ChatToolSessionContext.ReplyRoute(
            surface: "ios", sourceKey: routeKey,
            replyTo: route.replyTo, correlationId: msg.id)
        let request = TurnRequest(message: msg.text, sessionID: resolvedSessionID, fileAccess: chatFileAccess,
            surface: "ios", suppressUserAppend: suppressUserAppend,
            envelope: TurnEnvelope(surface: "ios", commandSignatureVerified: signatureVerified(msg),
                deliveryRoute: replyRoute),
            verifiedSessionID: resolvedSessionID, replyRoute: replyRoute, pinnedRunID: msg.id,
            replacementAssistantMessageID: .some(replacementAssistantMessageID))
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

        if isControlHandoff {
            return await answerControlHandoff(phone, resolvedSessionID: resolvedSessionID, admittedTurn: admittedTurn)
        }

        let takeover = signatureVerified(msg) ? await MacWorkContinuation.admit(msg.text) : nil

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
        let attribution = !suppressUserAppend && admittedTurn.messageAttribution?.speaker != .owner
            ? MessageAttribution.direct(turn: admittedTurn, surface: "ios") : admittedTurn.messageAttribution
        let turn = admittedTurn.with(\.macContinuation, takeover).with(\.messageAttribution, attribution)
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
        let progress = ICloudConflatedSender()
        let streamTask = Task.detached(priority: .userInitiated) { () -> MacSyncEngine.ICloudChatOutcome in
            await runPhoneTurn(phone, resolvedSessionID: resolvedSessionID, incomingAttachments: incomingAttachments,
                chatFileAccess: chatFileAccess, suppressUserAppend: suppressUserAppend,
                chatClient: chatClient, turn: turn, progress: progress)
        }
        sync.engine.registerActiveChatTask(streamTask, for: resolvedSessionID, runID: msg.id)
        let outcome = await streamTask.value
        progress.close()
        return await withTaskGroup(of: Void.self, returning: Bool.self) { group in
        group.addTask { await progress.finish() }
        sync.engine.unregisterActiveChatTask(for: resolvedSessionID, expecting: streamTask)
        return await deliverPhoneOutcome(outcome, phone, resolvedSessionID: resolvedSessionID, turnID: turnID,
            turn: turn, replyMetadata: replyMetadata)
        }
    }

    @MainActor
    private func answerControlHandoff(_ phone: ICloudPhoneCall, resolvedSessionID: String, admittedTurn: Turn) async -> Bool {
        let (msg, route, routeKey) = (phone.msg, phone.route, phone.routeKey)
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
            await sync.relay.sendICloudReplyPushNotification(text: response.output, sessionID: resolvedSessionID,
                correlationID: msg.id, kind: "reply")
            sync.engine.requestChatSnapshotPublication(includeTranscripts: true)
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

        port.received(in: resolvedSessionID)
        let anchorRoot = PersistenceCore.defaultDataRoot()
        let anchorOperation = "conversation.anchor:" + resolvedSessionID
        do {
            _ = try await ConversationAnchor.publish(
                sessionId: resolvedSessionID, source: "ios",
                conversationKind: try SessionConversation.checkedKind(resolvedSessionID, dataRoot: anchorRoot) ?? .unclassified,
                dataRoot: anchorRoot)
            RepairOwed.settle(anchorRoot, operation: anchorOperation,
                             evidence: .init(source: "conversation-anchor", id: resolvedSessionID))
        } catch {
            RepairOwed.owe(anchorRoot, id: anchorOperation, kind: .run,
                operation: anchorOperation, owner: "Conversation anchor",
                words: "The phone conversation was accepted, but its current-conversation anchor could not be published: \(error.localizedDescription)",
                lever: "Repair the conversation anchor store and publish the accepted session \(resolvedSessionID); do not replay its message.")
        }
        return nil
    }

    private func runPhoneTurn(
        _ phone: ICloudPhoneCall, resolvedSessionID: String, incomingAttachments: [NativeAgentShared.MultimodalAttachment],
        chatFileAccess: String, suppressUserAppend: Bool,
        chatClient: TurnRunner, turn: Turn, progress: ICloudConflatedSender
    ) async -> MacSyncEngine.ICloudChatOutcome {
        let (msg, route, routeKey) = (phone.msg, phone.route, phone.routeKey)
        let root = sync.dataRoot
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
                return await TurnTraceContext.$turnId.withValue(turn.id) { () -> MacSyncEngine.ICloudChatOutcome in
                    let presence = Mutex(PhoneTurnPresence())
                    let present: @Sendable (String?) -> Void = { line in
                        guard let line else { return }
                        sendICloudPresence(line, sender: progress, sessionID: resolvedSessionID,
                            correlationID: msg.id, replyTo: route.replyTo, targetSourceKey: routeKey)
                    }
                    present(presence.withLock { $0.heard() })
                    if helper {
                        let textProgress = Mutex(ICloudTextDeltaCoalescer())
                        do {
                            let reply = try await port.helperReply(message: msg.text, sessionID: resolvedSessionID,
                                attachments: incomingAttachments, fileAccess: chatFileAccess, progress: { event in
                                    present(presence.withLock { $0.line(after: event) })
                                    guard case .delta(let text) = event,
                                          let flush = textProgress.withLock({ $0.push(delta: text) }) else { return }
                                    sendICloudTextDelta(flush, turn: turn, sender: progress, sessionID: resolvedSessionID,
                                        correlationID: msg.id, replyTo: route.replyTo, targetSourceKey: routeKey)
                                }, turn: turn)
                            return .ran(.success(reply), partial: "")
                        } catch {
                            return .ran(.failure(error), partial: textProgress.withLock { $0.text })
                        }
                    }

                    let execution = chatClient.chatStreamExecution(
                        message: msg.text, sessionId: resolvedSessionID, model: "", reasoningEffort: "",
                        fileAccess: chatFileAccess, attachments: incomingAttachments, persona: nil, surface: "ios",
                        suppressUserAppend: suppressUserAppend,
                        replacementAssistantMessageID: turn.rows.replacementAssistantMessageID, turn: turn)
                    return await withTaskCancellationHandler {
                        var movement = ICloudTextDeltaCoalescer()
                        do {
                            for try await event in execution.events {
                                if Task.isCancelled { break }
                                present(presence.withLock { $0.line(after: event) })
                                guard case .delta(let text) = event, !text.isEmpty,
                                      let flush = movement.push(delta: text) else { continue }
                                sendICloudTextDelta(flush, turn: turn, sender: progress, sessionID: resolvedSessionID,
                                    correlationID: msg.id, replyTo: route.replyTo, targetSourceKey: routeKey)
                            }
                        } catch {
                            nativeLog("[iCloudBridge] phone stream ended with error for %@: %@", msg.id, error.localizedDescription)
                        }
                        return .ran(await execution.waitForProducerTermination(), partial: movement.text)
                    } onCancel: { execution.cancel() }
                }
            }
            if suppressUserAppend {
                return try await TurnAdmission.shared.runAlone(dataRoot: root, sessionID: resolvedSessionID, turn: turn, operation: operation)
            }
            let admitted = try await TurnAdmission.shared.run(dataRoot: root, sessionID: resolvedSessionID,
                arrival: TurnArrival(words: msg.text, attachments: incomingAttachments, surface: "ios", row: .shown),
                runID: msg.id, turn: turn, operation: operation)
            switch admitted {
            case .ran(let outcome): return outcome
            case .steered(let steered): return .steered(readBy: steered.turnID)
            }
        } catch {
            return .ran(.failure(error), partial: "")
        }
    }

    nonisolated static func bridgeAttachments(
        from attachments: [MultimodalAttachment],
        text: String,
        sessionID: String,
        correlationID: String,
        metadata: [String: String]
    ) throws -> [NativeAgentShared.MultimodalAttachment] {
        guard !attachments.isEmpty else { return [] }
        var previews = attachments.map { attachment in
            NativeAgentShared.MultimodalAttachment(
                id: attachment.id, type: "image", base64: "", mime: "image/jpeg",
                name: attachment.name.map { ($0 as NSString).deletingPathExtension + ".jpg" }
            )
        }
        var envelope = BridgeMessage.make(
            sender: "mac", text: text, sessionID: sessionID,
            correlationID: correlationID, metadata: metadata, attachments: previews
        )
        envelope.signature = String(repeating: "0", count: 64)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let remaining = NAChatMessageCodec.maxCloudKitRecordValueBytes
            - (try encoder.encode(envelope)).count - text.utf8.count - sessionID.utf8.count - 8192
        let imageBudget = max(0, remaining / attachments.count) * 3 / 8
        guard imageBudget > 0 else {
            throw DeviceSyncError.payloadTooLarge(
                actualBytes: NAChatMessageCodec.maxCloudKitRecordValueBytes - remaining,
                maximumBytes: NAChatMessageCodec.maxCloudKitRecordValueBytes
            )
        }
        for (index, attachment) in attachments.enumerated() {
            guard let path = attachment.path,
                  let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var dimension = 1400
            while true {
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: dimension
                ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                if data.length <= imageBudget {
                    previews[index].base64 = (data as Data).base64EncodedString()
                    previews[index].byteSize = data.length
                    break
                }
                guard dimension > 1 else {
                    throw DeviceSyncError.payloadTooLarge(actualBytes: data.length, maximumBytes: imageBudget)
                }
                dimension = max(1, dimension * 3 / 4)
            }
        }
        envelope = BridgeMessage.make(
            id: envelope.id, sender: "mac", text: text, sessionID: sessionID,
            correlationID: correlationID, metadata: metadata, attachments: previews,
            timestamp: envelope.timestamp
        )
        envelope.signature = String(repeating: "0", count: 64)
        _ = try NAChatMessageCodec.encode(envelope)
        return previews
    }

    func ensureChatSessionIndex(sessionID: String, dataRoot root: URL) async throws {
        if let bot = try BotDefinitionStore(dataRoot: root).definition(forSession: sessionID) {
            _ = try await StandingBotContinuity.openSession(for: bot, dataRoot: root)
            return
        }
        let sessionsPath = root
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("sessions.json")
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let entry: [String: JSONValue] = [
            "id": .string(sessionID),
            "title": .string("New Chat"),
            "createdAt": .string(nowISO),
            "updatedAt": .string(nowISO),
            "source": .string("ios"),
            "threadKind": .string(ChatThreadKind.direct.rawValue),
            "sourceKey": .string(try NativeAgentICloudBridgeConstants.mobileSourceKey),
            "archived": .bool(false),
            "messageCount": .int(0),
            ChatSessionIndexFile.transcriptGenerationKey: .int(0),
        ]
        let changed = try await DurableFiles.withFileLock(sessionsPath) { () async throws -> Bool in
            var sessions = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath)
            if sessions.contains(where: { row in
                guard case .string(let id)? = row["id"] else { return false }
                return id == sessionID
            }) {
                return false
            }
            sessions.insert(entry, at: 0)
            try ChatSessionIndexFile.write(sessions, to: sessionsPath)
            ChatSessionRetention.enforceBestEffort(
                dataRoot: root,
                rows: sessions,
                now: Date(),
                context: "AppDelegate.upsertMobileChatSessionRow"
            )
            return true
        }
        if changed {
            await MainActor.run {
                sync.engine.requestChatSnapshotPublication(includeTranscripts: false)
            }
        }
    }
}
