import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
import MacNerves
import PersistenceCore
import DeskCore
import SenseCore
import ProviderRouting
// Blueprint: | `ICloudIncomingTurnForwarder+Delivery.swift` | Signed phone reply progress, terminal publication and retained delivery. |

extension ICloudIncomingTurnForwarder {
    @MainActor
    func writeErrorReply(
        _ text: String,
        detail: String? = nil,
        partialReply: String? = nil,
        sessionID: String?,
        turnReachedTerminalState: Bool = false,
        needs: String? = nil,
        to phone: ICloudPhoneCall
    ) async -> Bool {
        let (msg, route, routeKey) = (phone.msg, phone.route, phone.routeKey)
        do {
            var metadata = [
                "kind": "error",
                "errorDetail": iCloudBridge.phoneErrorDetail(detail ?? text),
                "transport": "icloud",
                "source": "mac",
                "replyTo": route.replyTo,
                "targetSourceKey": routeKey
            ]
            if let needs { metadata["needs"] = needs }
            let body = partialReply.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            if body != nil { metadata["partialReply"] = "true" }
            _ = try await sync.bridge.sendChatMessage(
                text: body ?? text,
                sessionID: sessionID,
                correlationID: msg.id,
                metadata: metadata
            )
            await sync.relay.sendICloudReplyPushNotification(
                text: body ?? text,
                sessionID: sessionID,
                correlationID: msg.id,
                kind: "error"
            )
            port.completed(sessionID: sessionID)
            return true
        } catch {
            nativeLog("[iCloudBridge] failed to write error reply for msg %@: %@", msg.id, "\(error)")
            if turnReachedTerminalState {
                port.completed(sessionID: sessionID)
            }
            return turnReachedTerminalState
        }
    }

    @MainActor
    func finishWithoutReply(_ evidence: [String: String], _ phone: ICloudPhoneCall, _ resolvedSessionID: String,
                                    _ replyMetadata: [String: String]) async -> Bool {
        let msg = phone.msg
        let publicationID = iCloudBridge.noPostPublicationID(msg.id)
        do {
            var metadata = replyMetadata
            metadata["live"] = "true"
            metadata.merge(evidence, uniquingKeysWith: { _, new in new })
            _ = try await sync.bridge.sendChatMessage(text: "", sessionID: resolvedSessionID, correlationID: msg.id,
                metadata: metadata, messageID: publicationID)
            await port.completed(sessionID: resolvedSessionID)
            return true
        } catch {
            nativeLog("[iCloudBridge] no-post msg %@ settlement not sent: %@", msg.id, "\(error)")
            do {
                let state = try await sync.bridge.retainedNoPostState(id: publicationID, correlationID: msg.id)
                if state == "completed" {
                    await port.completed(sessionID: resolvedSessionID)
                    return true
                }
                if state == "publication_owed" { return true }
                await sync.bridge.noteNoPostDeliveryFailure(messageID: msg.id, cause: error.localizedDescription)
            } catch {
                await sync.bridge.noteNoPostDeliveryFailure(messageID: msg.id, cause: error.localizedDescription)
            }
            return false
        }
    }

    @MainActor
    func deliverPhoneOutcome(
        _ outcome: MacSyncEngine.ICloudChatOutcome, _ phone: ICloudPhoneCall, resolvedSessionID: String, turnID: String,
        turn: Turn, replyMetadata: [String: String]
    ) async -> Bool {
        let (msg, route, routeKey) = (phone.msg, phone.route, phone.routeKey)
        let response: ChatResponse
        switch outcome {
        case .undispatched:
            return false
        case .steered(let readBy):
            return await finishWithoutReply(["readBy": readBy], phone, resolvedSessionID, replyMetadata)
        case .ran(.success(let settled), _):
            response = settled
        case .ran(.failure(let error), let partial):
            if error is CancellationError {
                let text = partial.isEmpty ? "(cancelled)" : partial
                let retained = await sync.bridge.sendTerminalWithoutSavedReply(text, kind: "cancelled", to: msg,
                    sessionID: resolvedSessionID, route: route, partial: !partial.isEmpty, notifyCancellation: true)
                if retained { port.completed(sessionID: resolvedSessionID) }
                return retained
            }
            if let chatError = error as? ChatOrchestrationError,
               case .helperModelChoice(let sessionID, let reason, let message) = chatError {
                return await writeErrorReply(
                    message, partialReply: partial, sessionID: sessionID, turnReachedTerminalState: true,
                    needs: Self.needsInteractionEnvelope(kind: "model_choice", target: sessionID, reason: reason), to: phone
                )
            }
            return await writeErrorReply(
                "NativeAgent hit an error answering that message.",
                detail: ProviderRecoveryPolicy.userMessage(error) ?? ChatStreamErrorText.normalize(
                    NativeAppSecretRedactor.redactedRemoteErrorDetail(error.localizedDescription), retryAction: "Retry"),
                partialReply: partial, sessionID: resolvedSessionID, turnReachedTerminalState: true, to: phone
            )
        }

        if response.isSilentCompletion {
            do {
                let root = sync.dataRoot
                let silence = try await sync.storage.perform {
                    try SwiftNativeChatOrchestrationClient.silentTurn(
                        dataRoot: root, sessionId: resolvedSessionID, runId: turn.run, turnId: turn.id)
                }
                if let silence {
                    return await finishWithoutReply(["silence": silence], phone, resolvedSessionID, replyMetadata)
                }
                return await writeErrorReply("NativeAgent returned an empty reply. Check NativeAgent logs for that run.",
                    sessionID: resolvedSessionID, turnReachedTerminalState: true, to: phone)
            } catch {
                return await writeErrorReply("The turn's silence record could not be read; repair its experience storage.",
                    detail: error.localizedDescription, sessionID: resolvedSessionID, turnReachedTerminalState: true, to: phone)
            }
        }

        TurnTraceBus.fire(TurnTraceEvent(
            turnId: turnID, kind: "surface.replyDeliveryStarted", sessionId: resolvedSessionID,
            surface: "ios", payload: .object(["characters": .int(Int64(response.output.count))]), turn: turn))
        do {
            let verdict = try await sync.bridge.recoverReply(response, route: AgentBridgeCompletionRoute(
                surface: "ios", sessionId: resolvedSessionID, sourceKey: routeKey, replyTo: route.replyTo, correlationId: msg.id),
                firstPublication: true)
            if verdict == "completed", response.terminalState == .failed || response.terminalState == .stopped {
                let stopped = response.terminalState == .stopped
                let text = response.output.isEmpty
                    ? iCloudBridge.phoneErrorDetail(response.statusDetail
                        ?? (stopped ? "NativeAgent cancelled that reply." : "The reply could not be completed."))
                    : response.output
                await sync.relay.sendICloudReplyPushNotification(text: text, sessionID: resolvedSessionID,
                    correlationID: msg.id, kind: stopped ? "cancelled" : "error")
            }
        } catch {
            nativeLog("[iCloudBridge] failed to publish CloudKit reply for msg %@: %@", msg.id, error.localizedDescription)
        }
        // The producer already settled. Its answer and delivery obligation survive an unconfirmed upload.
        port.completed(sessionID: resolvedSessionID)
        return true
    }

    func sendICloudTextDelta(
        _ flush: ICloudTextDeltaFlush,
        turn: Turn,
        sender: ICloudConflatedSender,
        sessionID: String,
        correlationID: String,
        replyTo: String,
        targetSourceKey: String
    ) {
        sender.submit(key: "delta") {
            do {
                _ = try await sync.bridge.sendChatMessage(
                    text: flush.text,
                    sessionID: sessionID,
                    correlationID: correlationID,
                    metadata: [
                        "kind": "text_delta",
                        "seq": String(flush.sequence),
                        "flushReason": flush.reason.rawValue,
                        "coalesced": "true",
                        "chars": String(flush.text.count),
                        "transport": "icloud",
                        "source": "mac",
                        "replyTo": replyTo,
                        "targetSourceKey": targetSourceKey
                    ]
                )
                TurnTraceBus.fire(TurnTraceEvent(turnId: turn.id, kind: "phone.deltaAccepted",
                    sessionId: sessionID, surface: "ios", payload: .object([
                        "messageId": .string(correlationID), "seq": .int(Int64(flush.sequence))
                    ]), turn: turn))
            } catch {
                nativeLog("[iCloudBridge] failed text_delta seq=%d msg=%@: %@", flush.sequence, correlationID, "\(error)")
            }
        }
    }
}
