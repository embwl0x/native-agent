import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `MacSyncActionRouter+Table.swift` | Element-scoped phone Table mutations and checked owner readback. |

extension MacSyncActionRouter {
    func tableEditResponse(_ action: InboxAction) async -> [String: String] {
        let payload = action.payload
        let invalid = ["status": "error", "ok": "false", "code": "invalid_table_edit",
                       "message": "A table edit needs one element ID and only the fields for its action."]
        guard let verb = TableElementEdit.Verb(rawValue: action.action),
              let id = payload["id"], PartFace.Block.isTableSliceID(id) else { return invalid }
        var fields: [String: PartFace.Value]
        if verb == .put {
            let editable: Set<String> = ["type", "x", "y", "w", "h", "text", "color", "kind", "size",
                                        "from", "to", "fromSide", "toSide", "points", "width", "item", "piece"]
            guard let encoded = payload["fields"],
                  let decoded = try? JSONDecoder().decode([String: PartFace.Value].self, from: Data(encoded.utf8)),
                  !decoded.isEmpty, editable.isSuperset(of: decoded.keys) else { return invalid }
            let replacingText = decoded["text"] != nil && decoded["type"] == nil
            let opening = payload["openingText"]
            guard replacingText == (opening != nil), payload.count == (replacingText ? 3 : 2) else { return invalid }
            fields = decoded
            fields["if_text"] = opening.map(PartFace.Value.string)
        } else {
            guard payload.count == 1 else { return invalid }
            fields = [:]
        }
        let edit = TableElementEdit(verb, id, fields)
        let call = PartFace.Call(verb.rawValue, edit.arguments)
        let act = FaceAct.deskCommand(.init(command: verb.rawValue, handle: BoardDocument.tableRef, arguments: fields))
        let outcome: FaceActOutcome
        do {
            outcome = try await sync.owner.tools.personTap(call, PartFaces.Tap(page: "desk", row: id,
                action: call.action, door: "phone", device: action.clientId, chat: nil, decided: true))
        } catch { outcome = .interrupted(error) }
        if let failure = outcome.failure {
            let safe = EngineFaceActs.redacted(failure, act: act)
            return ["status": outcome.unresolved ? "outcome_unknown" : "error", "code": safe.code,
                    "message": safe.message, "effects": safe.effects.rawValue]
        }
        guard outcome.accepted, !outcome.unresolved else {
            return ["status": "outcome_unknown", "message": "The Mac has not confirmed this table edit.",
                    "effects": outcome.effects.rawValue]
        }
        var settled = ["status": "ok", "ok": "true", "effects": outcome.effects.rawValue]
        if case .int(let version)? = outcome.committed?.first(where: { $0.id == id })?.value {
            settled["version"] = String(version)
        }
        return settled
    }
}
