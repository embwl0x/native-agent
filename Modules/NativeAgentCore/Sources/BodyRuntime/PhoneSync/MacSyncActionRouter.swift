import Foundation
import MindCore
import MacNerves
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `MacSyncActionRouter.swift` | Signed paired-phone action dispatch, session control and selection responses. |

@MainActor
struct MacSyncActionRouter {
    struct SurfaceSelection: Equatable, Sendable {
        let surface: String
        let providerID: String
        let model: String
        let reasoningEffort: String
        let serviceTier: String
    }

    nonisolated static func surfaceSelection(
        from payload: [String: String]
    ) -> SurfaceSelection? {
        func clean(_ key: String) -> String {
            (payload[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let surface = clean("surface").lowercased()
        let providerID = clean("provider_id")
        let model = clean("model")
        let reasoning = clean("reasoning_effort").lowercased()
        let rawTier = clean("service_tier").lowercased()
        let serviceTier = rawTier.isEmpty ? "default" : rawTier
        guard MODEL_SURFACES.contains(surface), !providerID.isEmpty, !model.isEmpty,
              REASONING_EFFORT_OPTIONS.contains(reasoning),
              SERVICE_TIER_OPTIONS.contains(serviceTier) else {
            return nil
        }
        return SurfaceSelection(
            surface: surface,
            providerID: providerID,
            model: model,
            reasoningEffort: reasoning,
            serviceTier: serviceTier
        )
    }

    nonisolated static func canonicalSurfaceSelectionResponse(
        surface: String,
        providerID: String,
        model: String,
        reasoningEffort: String,
        serviceTier: String
    ) -> [String: String] {
        [
            "status": "ok",
            "ok": "true",
            "surface": surface,
            "surfaces": ProviderSurfaceGroups.members(of: surface).joined(separator: ","),
            "provider_id": providerID,
            "model": model,
            "reasoning_effort": reasoningEffort,
            "service_tier": serviceTier,
        ]
    }

    nonisolated static func unpinChatSessionID(from payload: [String: String]) -> String? {
        NativeAgentChatSessionID.normalizedPathComponent(
            payload["sessionId"]
        )
    }

    static func notificationReceiptResponse(
        payload: [String: String],
        confirm: (String, String, String) async -> Bool,
        receive: (String, String) async -> Void
    ) async -> [String: String] {
        let eventID = (payload["eventId"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard NativeAgentDeviceEventIdentity.isCanonical(eventID) else {
            return [
                "status": "error",
                "ok": "false",
                "code": "invalid_event_id",
                "message": "Notification receipt requires a canonical eventId.",
            ]
        }
        let direction = (payload["direction"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard direction == "mac_to_ios" || direction == "ios_to_mac" else {
            return [
                "status": "error",
                "ok": "false",
                "code": "invalid_direction",
                "message": "Notification receipt requires an explicit direction of mac_to_ios or ios_to_mac.",
            ]
        }
        let channel = String((payload["channel"] ?? "ios").prefix(80))
        guard await confirm(direction, eventID, channel) else {
            return [
                "status": "error",
                "ok": "false",
                "code": "receipt_persistence_failed",
                "message": "Notification receipt could not be filed; delivery was not marked received.",
                "eventId": eventID,
                "direction": direction,
                "channel": channel,
            ]
        }
        if direction == "mac_to_ios" {
            await receive(eventID, channel)
        }
        return [
            "status": "ok",
            "ok": "true",
            "eventId": eventID,
            "direction": direction,
            "channel": channel,
        ]
    }

    unowned let sync: DeviceSync
    var cancelChatTask: (String, [String]) -> MacSyncEngine.MacSyncChatCancelOutcome

    static func cancelChatRunIDs(from payload: [String: String]) -> [String] {
        let raw = payload["runId"] ?? ""
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func dispatch(_ action: InboxAction) async -> [String: String] {
        let pairingAcceptance: String?
        switch await sync.pairedPhones.authorize(action) {
        case .authorized(let acceptance):
            pairingAcceptance = acceptance
        case .pending(let message):
            return ["status": "pending", "ok": "false", "message": message, "result_class": "succeeded"]
        case .refused(let message):
            sync.engine.syncError = message
            return ["status": "error", "ok": "false", "code": "device_not_verified", "message": message]
        }
        let payload = action.payload
        let actionName = action.action
        var cognitiveResponse: [String: String]?
        let cognition = sync.cognition
        defer {
            Task {
                await cognition?.ingestOrganismSignal(
                    kind: .iPhoneReachable,
                    sourceOrgan: "ios",
                    intensity: 0.25,
                    valence: 0.08,
                    metadata: [
                        "action": .string(actionName),
                        "surface": .string("ios_icloud"),
                    ]
                )
            }
            if let response = cognitiveResponse {
                Task {
                    await cognition?.observeRemoteAction(
                        surface: "ios",
                        action: actionName,
                        payload: payload,
                        response: response
                    )
                }
            }
        }

        func observed(_ response: [String: String]) -> [String: String] {
            if actionName != "faceAction" || (payload["checking"] != "true" && InboxAction.responseResultClass(response) == "succeeded") {
                cognitiveResponse = response
            }
            return response
        }

        do {
            switch action.action {
            case "get_agent_thread", "send_agent_message": return observed(try await helpersAction(action))
            case "chat_history_page": return observed(try await chatHistoryPage(action))
            case "faceRead":
                return try await faceReadResponse(action)
            case "pairDevice":
                guard let pairingAcceptance else {
                    return ["status": "error", "ok": "false", "code": "device_not_verified", "message": "The pairing acceptance is unavailable."]
                }
                return ["status": "ok", "ok": "true", "message": "This phone is paired.",
                        NAPairingConfirmation.acceptanceField: pairingAcceptance]
            case NAPairingConfirmation.acknowledgement:
                guard await sync.pairedPhones.confirm(id: action.clientId,
                                                      acceptance: payload[NAPairingConfirmation.acceptanceField] ?? "") else {
                    let reason = sync.pairedPhones.message ?? "The confirmation could not be saved."
                    sync.bridge.pairingConfirmationNote = "The iPhone's confirmation was not taken: \(reason)"
                    sync.bridge.deliverOwedPairingConfirmations()
                    return ["status": "error", "ok": "false", "message": reason]
                }
                sync.bridge.pairingConfirmationNote = nil
                return ["status": "ok", "ok": "true", "message": "This Mac has the phone's confirmation."]

            case "approveApproval", "rejectApproval", "cancelApproval":
                guard let id = payload["approvalId"], !id.isEmpty else {
                    return observed(["status": "error", "ok": "false", "message": "Missing approvalId"])
                }
                return observed(try await phoneApprovalResponse(id: id,
                    decision: String(action.action.dropLast("Approval".count)), device: action.clientId))
            case "interaction_action":
                guard payload.count == 1, let sealed = payload[SecretActionEnvelope.field] else {
                    return ["status": "error", "ok": "false", "message": "The card answer must be sealed by the paired phone."]
                }
                let fields = try await sync.storage.perform {
                    guard let encoded = try PairingSecret.existingSecretBase64(), let secret = Data(base64Encoded: encoded) else {
                        throw PartCallError(code: "pairing_unavailable", message: "The pairing secret is unavailable; the card was not answered.")
                    }
                    return try SecretActionEnvelope.open(sealed, secret: secret, actionID: action.msgId, actionName: action.action)
                }
                return try await sync.owner.answerPhoneInteraction(fields, device: action.clientId)
            case "inboxAction":
                return observed(try await phoneInboxResponse(action))

            case "faceAction":
                return observed(try await faceActionResponse(action))

            case TableElementEdit.Verb.put.rawValue, TableElementEdit.Verb.cross.rawValue, TableElementEdit.Verb.remove.rawValue:
                return await tableEditResponse(action)

            case "workActivityState":
                return try await workActivityStateResponse(action)

            case "registerWorkActivity":
                return try await registerWorkActivityResponse(action)

            case "registerPushToken":
                return try await registerPushTokenResponse(action)

            case "recordNotificationReceipt":
                return observed(await Self.notificationReceiptResponse(
                    payload: payload,
                    confirm: { direction, eventID, channel in
                        await iCloudBridge.confirmChatDeliveryReceipt(
                            direction: direction,
                            eventID: eventID,
                            channel: channel,
                            dataRoot: PersistenceCore.defaultDataRoot()
                        )
                    },
                    receive: { eventID, channel in
                        await sync.relay.receiveDeliveryPrediction(
                            eventID: eventID,
                            channel: channel
                        )
                        await sync.retryRequestedResults()
                    }
                ))

            case "steerChat":
                return observed(await steerChat(payload))

            case "cancelChat":
                return observed(try await cancelChatResponse(action))

            case "unpinChatSession":
                return observed(try await unpinChatSessionResponse(action))

            case "configure_surface_selection":
                return observed(try await surfaceSelectionResponse(action))

            case "mac_control":
                let request = TurnRequest(message: "", sessionID: nil, surface: "ios",
                    envelope: TurnEnvelope(surface: "ios", commandSignatureVerified: true), pinnedRunID: action.msgId)
                return try await sync.owner.remoteMacControl(payload: payload, turn: request.turn(dataRoot: sync.dataRoot))

            default:
                return observed(["status": "error", "message": "Unknown action: \(action.action)"])
            }
        } catch ApprovalInboxError.resolutionNotAuthorized(_, let reason) {
            return observed([
                "status": "error",
                "error": "approval_local_only",
                "message": reason,
            ])
        } catch {
            if action.action == "faceRead" { return ["status": "error", "ok": "false", "message": error.localizedDescription] }
            return observed(["status": "error", "message": error.localizedDescription])
        }
    }

}

extension MacSyncActionRouter {

    func steerChat(_ payload: [String: String]) async -> [String: String] {
        guard let sessionId = payload["sessionId"].flatMap(NativeAgentChatSessionID.normalizedPathComponent),
              let runId = payload["runId"], UUID(uuidString: runId) != nil,
              let text = payload["text"], !text.isEmpty, text.utf8.count <= 64_000 else {
            return ["status": "error", "ok": "false", "message": "steerChat needs a chat, a run id and its words."]
        }
        guard let routeKey = payload["routeKey"], AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey(routeKey) else {
            return ["status": "error", "ok": "false",
                    "message": "steerChat needs routeKey naming this iPhone (accepted: iphone, iphone:<device name>); nothing was steered."]
        }
        let route = ChatToolSessionContext.ReplyRoute(surface: "ios", sourceKey: routeKey, replyTo: "iphone", correlationId: runId)
        let bridge = sync.bridge
        let attempt = UUID().uuidString
        func tell(_ kind: String, _ words: String) async -> Bool {
            let id = "steer-" + MacSyncSnapshotIntegrity.digest(Data("\(runId)\n\(attempt)\n\(kind)".utf8))
            do {
                _ = try await bridge.sendChatMessage(text: words, sessionID: sessionId, correlationID: runId,
                    metadata: ["kind": kind, "transport": "icloud", "source": "mac", "replyTo": "iphone",
                               "targetSourceKey": routeKey, "steering": "true"], messageID: id)
                return true
            } catch {
                bridge.syncStatus = "Phone steering outcome delivery remains owed: \(error.localizedDescription)"
                nativeLog("[MacSyncEngine] steering outcome %@ remains owed: %@", id, error.localizedDescription)
                return false
            }
        }
        let turnIsOpen = await ChatTurnSteering.shared.isTurnOpen(sessionId: sessionId)
        do {
            try await iCloudBridge.importStoredStop(runID: runId, dataRoot: sync.dataRoot)
            if try ChatCancelFlag.isStopped(dataRoot: sync.dataRoot, sessionId: sessionId, runId: runId) {
                _ = await tell("steered", "Stopped before it was read")
                return ["status": "ok", "ok": "true", "steered": "true"]
            }
        } catch {
            return ["status": "error", "ok": "false", "message": "Steering was refused because the request's Stop record could not be read."]
        }
        guard turnIsOpen else {
            return ["status": "ok", "ok": "true", "steered": "false"]
        }
        let turn = TurnRequest(message: text, sessionID: sessionId, surface: "ios",
            envelope: TurnEnvelope(surface: "ios", commandSignatureVerified: true, deliveryRoute: route),
            verifiedSessionID: sessionId, replyRoute: route, pinnedRunID: runId).turn(dataRoot: sync.dataRoot)
        let held: Turn
        do { held = try TurnAdmission.registerStop(turn, sessionID: sessionId) }
        catch {
            return ["status": "error", "ok": "false", "message": error.localizedDescription]
        }
        let wait = Task {
            try await TurnAdmission.shared.run(dataRoot: held.dataRoot, sessionID: sessionId,
                arrival: TurnArrival(words: text, surface: "ios", row: .shown), turn: held) { _ in }
        }
        let engine = sync.engine
        engine.waitingSteers[sessionId, default: [:]][runId] = { wait.cancel() }
        Task {
            let result = await wait.result
            let wasWaiting = engine.waitingSteers[sessionId]?.removeValue(forKey: runId) != nil
            TurnAdmission.releaseStop(held)
            switch result {
            case .success(.steered): _ = await tell("steered", "Read in the reply in progress")
            case .failure(let error) where error is CancellationError: _ = await tell("steered", "Stopped before it was read")
            case .success(.ran) where !wasWaiting: _ = await tell("steered", "Stopped before it was read")
            case .success(.ran): _ = await tell("steer_returned", "Sending it as its own message")
            case .failure(let error):
                _ = await tell("notice", "Steering admission failed: \(error.localizedDescription). "
                    + "Your message remains queued. Review the cause, then choose Steer or Send from its queue control.")
            }
        }
        return ["status": "ok", "ok": "true", "steered": "true"]
    }

    func cancelChatResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        let api = try sync.owner
        guard Set(payload.keys).isSubset(of: ["sessionId", "source", "sourceKey", "runId"]) else {
            return ["status": "error", "ok": "false", "code": "invalid_payload",
                "message": "cancelChat requires current sessionId, source, sourceKey and runId fields."]
        }
        var sessionId = payload["sessionId"] ?? ""
        let sourceKey = payload["sourceKey"] ?? ""
        if sessionId.isEmpty, !sourceKey.isEmpty {
            let sessions = try await api.transcripts.list()
            sessionId = sessions.first(where: { $0.sourceKey == sourceKey })?.id ?? ""
        }
        if !sessionId.isEmpty {
            guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
                return [
                    "status": "error",
                    "ok": "false",
                    "code": "invalid_session_id",
                    "message": "cancelChat rejected an invalid sessionId.",
                ]
            }
            let runIDs = Self.cancelChatRunIDs(from: payload)
            let targets: [String]
            var stopsHere = runIDs.isEmpty
            if runIDs.isEmpty {
                let request = try ChatCancelFlag.request(dataRoot: sync.dataRoot, sessionId: safeSessionId)
                try await ChatCancelFlag.save(request)
                targets = request.runIDs
            } else {
                targets = runIDs
                for runID in runIDs {
                    if try await iCloudBridge.requestChatStop(session: safeSessionId, runID: runID, dataRoot: sync.dataRoot) {
                        stopsHere = true
                    }
                }
            }
            let cancelOutcome = targets.isEmpty ? .noActiveTask : cancelChatTask(safeSessionId, targets)
            guard stopsHere || cancelOutcome == .cancelled || runIDs.isEmpty else {
                return [
                    "status": "pending",
                    "ok": "false",
                    "sessionId": safeSessionId,
                    "message": "The Mac has not received that request yet; it stops the moment it arrives.",
                ]
            }
            return [
                "status": "ok",
                "ok": "true",
                "sessionId": safeSessionId,
                "taskCancelled": "true",
            ]
        }
        return [
            "status": "error",
            "ok": "false",
            "code": "not_implemented",
            "message": "source-key cancel not wired natively; provide sessionId.",
        ]
    }

    func unpinChatSessionResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        guard let sessionId = Self.unpinChatSessionID(from: payload) else {
            return [
                "status": "error",
                "ok": "false",
                "code": "invalid_session_id",
                "message": "unpinChatSession requires a valid sessionId.",
            ]
        }
        let changed = try await sync.owner.closePinnedChatSession(sessionId)
        if changed {
            await MainActor.run {
                sync.engine.requestChatSnapshotPublication(
                    includeTranscripts: false
                )
            }
        }
        return [
            "status": "ok",
            "ok": "true",
            "applied": "true",
            "changed": changed ? "true" : "false",
            "sessionId": sessionId,
            "pinned": "false",
        ]
    }

    func surfaceSelectionResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        let api = try sync.owner
        guard let request = Self.surfaceSelection(from: payload) else {
            return [
                "status": "error",
                "ok": "false",
                "message": "A complete valid provider/model/reasoning/tier tuple is required for a canonical surface",
            ]
        }
        let recovered = try await api.providers.saveSurfaceSelection(
            surface: request.surface,
            model: request.model,
            reasoningEffort: request.reasoningEffort,
            serviceTier: request.serviceTier,
            providerID: request.providerID
        )
        guard let preference = ProviderRoutingSurfaceLookup.value(
                  recovered.preferences, request.surface),
              let providerID = ProviderRoutingSurfaceLookup.value(
                  recovered.activeProviders, request.surface),
              !providerID.isEmpty else {
            throw ProviderRoutingError.configurationFailed(
                "Surface selection did not recover a complete tuple"
            )
        }
        var response = Self.canonicalSurfaceSelectionResponse(
            surface: request.surface,
            providerID: providerID,
            model: preference.model,
            reasoningEffort: preference.reasoningEffort,
            serviceTier: preference.serviceTier
        )
        response["modelReadbackRevision"] = String(recovered.revision)
        return response
    }
}
