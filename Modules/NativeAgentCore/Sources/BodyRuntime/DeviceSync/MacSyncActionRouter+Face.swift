import Foundation
import NativeAgentShared
// Blueprint: | `MacSyncActionRouter+Face.swift` | Bounded phone Face reads and action responses. |

extension MacSyncActionRouter {
    func faceReadResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        let api = try sync.owner
        guard let raw = payload["request"], let rawCursor = payload["cursor"], let cursor = Int(rawCursor) else {
            throw PartCallError(code: "invalid_face_read", message: "faceRead requires a document request and cursor.")
        }
        let request = try JSONDecoder().decode(DocumentRequest.self, from: Data(raw.utf8))
        let page = try await api.documentPage(request, cursor: cursor, revision: payload["revision"], device: action.clientId)
        let response = ["status": "ok", "ok": "true", "page": String(decoding: try JSONEncoder().encode(page), as: UTF8.self)]
        let secret = try sync.engine.pairingSecret()
        let body = try sync.engine.actionResponse(response, for: action, secret: secret)
        let message = try sync.bridge.cloudKitActionResponseMessage(body, correlationID: action.msgId, secret: secret)
        let bytes = try NAChatMessageCodec.recordValueBytes(NAChatMessageCodec.encode(message))
        guard bytes <= Self.historyPageByteBudget else {
            throw DeviceSyncError.payloadTooLarge(actualBytes: bytes, maximumBytes: Self.historyPageByteBudget)
        }
        return response
    }

    func faceActionResponse(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        let api = try sync.owner
        guard let page = payload["page"], !page.isEmpty,
              let row = payload["row"], !row.isEmpty,
              let faceAction = payload["action"], !faceAction.isEmpty else {
            return ["status": "error", "ok": "false", "code": "invalid_face_action",
                    "message": "faceAction requires page, row and action."]
        }
        do {
            if payload["answers"] == "true" {
                guard let encoded = payload["expectedCall"] else {
                    throw PartCallError(code: "drawn_call_missing", message: "Read the page before acting.")
                }
                let call = try JSONDecoder().decode(PartFace.Call.self, from: Data(encoded.utf8))
                guard let operation = payload["operation"].flatMap(UUID.init(uuidString:)) else {
                    throw PartCallError(code: "operation_missing", message: "The page act needs its operation identity.")
                }
                let undoOf = try payload["undoOf"].map { text in
                    guard let id = UUID(uuidString: text) else {
                        throw PartCallError(code: "undo_invalid", message: "The inverse needs its original operation identity.")
                    }
                    return id
                }
                let values = try payload["values"].map { encoded in
                    do { return try JSONDecoder().decode([String: PartFace.Value].self, from: Data(encoded.utf8)) }
                    catch { throw PartCallError(code: "invalid_form_values", message: "Form values must be a JSON object of named fields.") }
                }
                let outcome = try await api.faceOutcome(page: page, row: row, action: faceAction,
                    value: payload["value"], values: values, formRevision: payload["formRevision"],
                    device: action.clientId, expecting: call, operation: operation,
                    undoOf: undoOf, checking: payload["checking"] == "true", expectedPageRevision: payload["expectedPageRevision"])
                var response = ["status": outcome.unresolved ? "outcome_unknown" : (outcome.accepted ? "ok" : "error"),
                    "effects": outcome.effects.rawValue,
                    "outcome": String(decoding: try JSONEncoder().encode(outcome), as: UTF8.self)]
                if !outcome.unresolved { response["ok"] = outcome.failure == nil && outcome.accepted ? "true" : "false" }
                if let words = outcome.failure?.localizedDescription ?? outcome.words { response["message"] = words }
                return response
            }
            guard payload["values"] == nil, payload["formRevision"] == nil else {
                throw PartCallError(code: "drawn_call_missing", message: "Submit forms through their drawn call and retained operation.")
            }
            let words = try await api.faceAction(page: page, row: row, action: faceAction, value: payload["value"],
                device: action.clientId, expectedPageRevision: payload["expectedPageRevision"])
            var response = ["status": "ok", "ok": "true"]
            if let words { response["message"] = words }
            return response
        } catch let error as PartCallError {
            return ["status": "error", "ok": "false", "code": error.code, "message": error.message]
        }
    }
}
