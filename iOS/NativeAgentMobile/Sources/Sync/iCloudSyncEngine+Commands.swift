import Darwin
import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+Commands.swift` | Signed phone commands for Desk edits, face outcomes, Inbox decisions, Mac controls, settings and provider selection |

extension iCloudSyncEngine {
    func sendTableEdit(_ edit: TableElementEdit, openingText: String?, observeDispatch: @escaping @MainActor (String?) -> Void) async throws -> String {
        guard edit.fields["crossed"] == nil || MobileDeskBoard.takesMarkStates else {
            throw WireFailure(code: "mac_update_needed", message: "Update NativeAgent on your Mac to cross off a mark from here. Nothing was sent.",
                cause: nil, effects: .none)
        }
        var payload = ["id": edit.id]
        if edit.verb == .put {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            payload["fields"] = String(decoding: try encoder.encode(edit.fields), as: UTF8.self)
            payload["openingText"] = openingText
        } else if MobileDeskBoard.takesMarkStates {
            if case .bool(let crossed)? = edit.fields["crossed"] { payload["crossed"] = String(crossed) }
            payload["openingText"] = edit.opening
        }
        let request = InboxAction.make(action: edit.verb.rawValue, payload: payload)
        return try await sendAction(request, observeDispatch: observeDispatch)
    }

    func tableEditVersion(_ response: [String: String]) throws -> Int? {
        do { _ = try requireSuccessfulActionResponse(response) }
        catch SyncError.macRejected(let message) {
            throw WireFailure(code: response["code"] ?? "table_edit_refused", message: message, cause: nil,
                effects: response["effects"].flatMap(FaceEffects.init(rawValue:)) ?? .none)
        }
        guard let value = response["version"] else { return nil }
        guard let version = Int(value), version >= 0 else {
            throw SyncError.responseUnconfirmed("The Mac returned an unreadable table revision. Read the table before editing again.")
        }
        return version
    }

    func faceOutcome(page: String, submission: FaceActSubmission, shown: String? = nil) async -> FaceActOutcome {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var payload = ["page": page, "row": submission.row, "action": submission.action, "answers": "true",
                "operation": submission.id.uuidString, "expectedCall": String(decoding: try encoder.encode(submission.expectedCall), as: UTF8.self)]
            payload[BridgeMessage.shownRequestKey] = shown
            if let value = submission.value { payload["value"] = value }
            if let values = submission.values {
                payload["values"] = String(decoding: try encoder.encode(values), as: UTF8.self)
            }
            if let revision = submission.formRevision { payload["formRevision"] = revision }
            if let undoOf = submission.undoOf { payload["undoOf"] = undoOf.uuidString }
            if submission.checking { payload["checking"] = "true" }
            let response = try await sendActionAndWait(InboxAction.make(action: "faceAction", payload: payload))
            guard let encoded = response["outcome"] else {
                throw WireFailure(code: "page_reply_unconfirmed", message: "The Mac did not return this page action's outcome.",
                                  cause: response["message"], effects: .unknown)
            }
            return try JSONDecoder().decode(FaceActOutcome.self, from: Data(encoded.utf8))
        } catch { return .interrupted(error) }
    }

    func inboxDecision(id: String, approve: Bool, pairing: String, shown: String? = nil) async throws -> (row: PartFace.Row, submission: FaceActSubmission) {
        await faces.settled()
        guard pairing == AgentNameCache.fingerprint(pairingStore?.iCloudPairingSecret) else { throw SyncError.notSigned }
        if let held = heldDecision(id: id, approve: approve, shown: shown, pairing: pairing) { return held }
        await refreshPages()
        guard pairing == AgentNameCache.fingerprint(pairingStore?.iCloudPairingSecret) else { throw SyncError.notSigned }
        if let read = heldDecision(id: id, approve: approve, shown: shown, pairing: pairing) { return read }
        throw SyncError.unsupported("Read this page on the \(PhoneDevice.name) before acting on its row.")
    }

    private func heldDecision(id: String, approve: Bool, shown: String?, pairing: String) -> (row: PartFace.Row, submission: FaceActSubmission)? {
        let snapshot = faces["inbox"]
        let sections = (snapshot?.levers ?? []) + (snapshot?.keyLevers ?? []) + (snapshot?.drawnFace?.sections ?? [])
        let decision: InboxActionVocabulary.ApprovalAction = approve ? .approve : .reject
        let action = decision.rawValue
        for row in sections.lazy.flatMap(\.rows) where row.id == id {
            guard let call = row.actions?.first(where: { $0.id == action })?.call else { continue }
            return (row, .init(id: StableHash.sha256UUID(utf8: "decision:\(pairing):\(id):\(action)" + (shown.map { ":" + $0 } ?? "")), row: id, action: action, value: nil, expectedCall: call))
        }
        return nil
    }

    @discardableResult
    func registerPushToken(token: String, environment: String, bundleId: String, deviceId: String = "ios") async throws -> [String: String] {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw SyncError.unsupported("Missing APNS device token")
        }
        let action = InboxAction.make(action: "registerPushToken", payload: [
            "token": cleanToken,
            "environment": environment,
            "bundleId": bundleId,
            "deviceId": deviceId,
        ])
        return try requireSuccessfulActionResponse(await sendActionAndWait(action))
    }

    private func macControlResult(_ action: InboxAction) async throws -> String {
        let raw = try await sendActionAndWait(action)
        let result: [String: String]
        do { result = try requireSuccessfulActionResponse(raw) }
        catch {
            if case SyncError.approvalRequired = error { throw error }
            if raw["effects"] == "none" {
                throw WireFailure(code: raw["code"] ?? "mac_control_refused", message: error.localizedDescription,
                    cause: nil, effects: .none)
            }
            throw error
        }
        if result["blocked"] == "true" {
            throw WireFailure(code: result["code"] ?? "mac_control_blocked",
                message: result["message"] ?? result["error"] ?? "Mac control denied.", cause: nil, effects: .none)
        }
        guard let text = result["result"] else {
            throw SyncError.responseUnconfirmed("The Mac's signed control reply omitted its result. Read the Mac outcome before submitting again.")
        }
        return text
    }

    private func sendMacControl(_ action: PhoneMacControlAction, arguments: [String: String]) async throws -> String {
        try await macControlResult(InboxAction.make(action: "mac_control", payload: action.payload(arguments)))
    }

    func macNotify(title: String, message: String) async throws -> String {
        try await sendMacControl(.notification, arguments: ["title": title, "message": message])
    }

    func macSetVolume(percent: Int) async throws -> String {
        guard MacVolumeControlPresentation.isValid(percent: percent) else {
            throw SyncError.unsupported("Volume must be between \(MacVolumeRequest.percentLimitsText).")
        }
        return try await sendMacControl(.volume, arguments: ["value": "\(percent)"])
    }

    func macSpotlight(query: String) async throws -> String {
        try await sendMacControl(.spotlight, arguments: ["query": query])
    }


    func configureSurfaceSelection(_ write: ChatChoiceWrite) async throws {
        let lifecycle = lifecycleGeneration
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let action = InboxAction.make(action: "configure_surface_selection", payload: [
            "write": String(decoding: try encoder.encode(write), as: UTF8.self)
        ])
        let result = try await sendActionAndWait(action)
        guard lifecycle == lifecycleGeneration else { throw CancellationError() }
        let conflict = result["code"] == "chat_choice_changed"
        if !conflict { _ = try requireSuccessfulActionResponse(result) }
        func required(_ key: String) throws -> String {
            guard let value = result[key], !value.isEmpty,
                  value == value.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw SyncError.persistence("Mac selection response omitted canonical \(key) state")
            }
            return value
        }
        let confirmed = try required("surface")
        let surfaces = try required("surfaces").split(separator: ",").map(String.init)
        let preference = NAProviderSurfaceSelection(
            providerID: try required("provider_id"), model: try required("model"),
            reasoningEffort: try required("reasoning_effort"), serviceTier: try required("service_tier")
        )
        guard confirmed == "ios", surfaces.contains(confirmed),
              preference.serviceTier == "default" || preference.serviceTier == "priority" else {
            throw SyncError.persistence("Mac selection response did not confirm the requested surface's canonical tuple")
        }
        guard let revision = result["modelReadbackRevision"].flatMap(Double.init), revision.isFinite else {
            throw SyncError.persistence("The Mac did not return the saved model selection revision.")
        }
        for surface in surfaces where revision >= (surfaceModelRevisions[surface] ?? 0) {
            applyModelRevision(revision, selection: preference, for: surface, conflict: conflict)
            surfaceModels[surface] = preference
        }
        if conflict {
            throw WireFailure(code: "chat_choice_changed", message: result["message"] ?? "I kept the newer Chat choice.",
                cause: nil, effects: .none)
        }
    }
}
