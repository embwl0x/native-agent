import Foundation
import MindCore
import MacNerves
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `MacSyncActionRouter.swift` | Signed paired-phone action dispatch, a phone that newly asks to pair raised to the user, session control and selection responses. |

@MainActor
struct MacSyncActionRouter {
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
        case .status(let phone):
            let paired = phone?.status == .paired
            var result = ["status": "ok", "ok": "true", "paired": paired ? "true" : "false"]
            if paired { result[NAPairingConfirmation.acceptanceField] = phone?.acceptance }
            return result
        case .authorized(let acceptance):
            pairingAcceptance = acceptance
        case .pending(let message, let phone):
            if let phone { await sync.askToPair(phone) }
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
            case "faceRead":
                return try await faceReadResponse(action)
            case MadeFileRequest.action:
                return try await madeFileResponse(action)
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

            case "faceAction":
                return observed(try await faceActionResponse(action))

            case TableElementEdit.Verb.put.rawValue, TableElementEdit.Verb.cross.rawValue, TableElementEdit.Verb.remove.rawValue:
                return await tableEditResponse(action)

            case "workActivityState":
                return try await workActivityStateResponse(action)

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
                        ReplyRecovery.ResultsChanged(root: sync.dataRoot).post()
                    }
                ))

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
        } catch {
            if ["faceRead", MadeFileRequest.action].contains(action.action) {
                var refused = ["status": "error", "ok": "false", "message": error.localizedDescription]
                refused["code"] = PartCallError(coded: error)?.code
                return refused
            }
            return observed(["status": "error", "message": error.localizedDescription])
        }
    }
}

extension MacSyncActionRouter {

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
            if payload["runId"] != nil && runIDs.isEmpty {
                return ["status": "error", "ok": "false", "message": "Stop needs the name of the work to stop."]
            }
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
                    "status": "ok",
                    "ok": "true",
                    "stopStored": "true",
                    "sessionId": safeSessionId,
                    "message": "I’ve saved Stop for that request if it arrives.",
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
        let providers = try sync.owner.providers
        let payload = action.payload
        let current = try await providers.routing.checkedRoutingSnapshot()
        let baseline = providers.faceSelections(current)["chat"]
        let request: ChatChoiceWrite
        if let encoded = payload["write"] {
            request = try JSONDecoder().decode(ChatChoiceWrite.self, from: Data(encoded.utf8))
            guard request.expectedBaseline != nil, request.matchesEdit else { throw ProviderRoutingError.invalidRequest }
            guard request.expectedRevision == current.revision, request.expectedBaseline == baseline else {
                return try await selectionConflict(providers, current)
            }
        } else {
            func clean(_ key: String) -> String {
                (payload[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let tier = clean("service_tier").lowercased()
            guard clean("surface").lowercased() == "ios", tier.isEmpty || SERVICE_TIER_OPTIONS.contains(tier),
                  let sent = NativeTimestampFormat.parsePlainISO8601(action.createdAt) else {
                throw ProviderRoutingError.invalidRequest
            }
            let choice = ProviderTurnChoice(provider: clean("provider_id"), model: clean("model"),
                reasoningEffort: clean("reasoning_effort").lowercased(), fast: tier == "priority")
            let edit: ChatChoiceEdit
            if choice.provider != baseline?.provider || choice.model != baseline?.model { edit = .selection }
            else if choice.reasoningEffort != baseline?.reasoningEffort { edit = .reasoning }
            else { edit = .fast }
            request = .init(choice: choice, expectedBaseline: baseline, expectedRevision: current.revision, edit: edit)
            if choice == baseline { return try selectionReply(current) }
            guard request.matchesEdit, sent.timeIntervalSince1970 >= current.revision.rounded(.down) else {
                return try await selectionConflict(providers, current)
            }
        }
        guard !request.choice.provider.isEmpty, !request.choice.model.isEmpty,
              REASONING_EFFORT_OPTIONS.contains(request.choice.reasoningEffort) else {
            throw ProviderRoutingError.invalidRequest
        }
        do {
            return try selectionReply(await providers.saveChatChoice(request))
        } catch let issue as WireFailure where issue.code == "chat_choice_changed" {
            return try await selectionConflict(providers, providers.routing.checkedRoutingSnapshot())
        }
    }

    private func selectionConflict(_ providers: ProvidersFacade, _ current: ProviderRoutingSnapshot) async throws -> [String: String] {
        await providers.publishCommittedRouting(current)
        await providers.refreshSessionsAfterRoutingWrite()
        return try selectionReply(current, conflict: true)
    }

    private func selectionReply(_ routing: ProviderRoutingSnapshot, conflict: Bool = false) throws -> [String: String] {
        guard let preference = routing.preferences["chat"], let provider = routing.activeProviders["chat"], !provider.isEmpty else {
            throw ProviderRoutingError.configurationFailed("I couldn’t read a complete Chat choice.")
        }
        var response = [
            "status": "ok", "ok": "true", "surface": "ios",
            "surfaces": ProviderSurfaceGroups.chat.surfaces.joined(separator: ","),
            "provider_id": provider, "model": preference.model,
            "reasoning_effort": preference.reasoningEffort, "service_tier": preference.serviceTier,
            "modelReadbackRevision": String(routing.revision)
        ]
        guard conflict else { return response }
        let words = "I couldn’t apply the iPhone edit. Chat uses \(provider) · \(preference.model), "
            + "thinking \(preference.reasoningEffort), Fast \(preference.serviceTier == "priority" ? "on" : "off")."
        SystemToastCenter.shared.push(info: words)
        response["status"] = "error"
        response["ok"] = "false"
        response["code"] = "chat_choice_changed"
        response["message"] = words
        return response
    }
}
