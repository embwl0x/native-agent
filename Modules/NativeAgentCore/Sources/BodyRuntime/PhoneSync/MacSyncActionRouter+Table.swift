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
        } else {
            guard Set(payload.keys).isSubset(of: verb == .cross ? ["id", "crossed", "openingText"] : ["id", "openingText"]) else { return invalid }
            fields = [:]
            if let meant = payload["crossed"] {
                guard let crossed = Bool(meant) else { return invalid }
                fields["crossed"] = .bool(crossed)
            } else if verb == .cross {
                let dataRoot = sync.dataRoot
                do {
                    guard try await !sync.storage.perform({ try Self.isMark(id, dataRoot: dataRoot) }) else {
                        return ["status": "error", "ok": "false", "code": "mark_state_missing", "effects": FaceEffects.none.rawValue,
                                "message": "Update NativeAgent on your iPhone to cross off a mark from there. Nothing changed."]
                    }
                } catch {
                    return ["status": "error", "ok": "false", "code": "table_unavailable", "effects": FaceEffects.none.rawValue,
                            "message": "The table could not be read, so nothing changed: \(error.localizedDescription)"]
                }
            }
        }
        let edit = TableElementEdit(verb, id, fields, opening: payload["openingText"])
        let call = PartFace.Call(verb.rawValue, edit.arguments)
        let act = FaceAct.deskCommand(.init(command: verb.rawValue, handle: BoardDocument.tableRef, arguments: edit.arguments))
        let outcome: FaceActOutcome
        do {
            outcome = try await sync.owner.tools.personTap(call, PartFaces.Tap(page: "desk", row: id,
                action: call.action, door: "phone", device: action.clientId, chat: nil, decided: true))
        } catch { outcome = .interrupted(error) }
        if let failure = outcome.failure {
            let safe = FaceActRouter.redacted(failure, act: act)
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

    private nonisolated static func isMark(_ id: String, dataRoot: URL) throws -> Bool {
        let studio = MakeStudio(dataRoot: dataRoot)
        guard let version = try studio.readMeta(MakeStudio.tableRef)?.versions.last else { return false }
        return try studio.board(MakeStudio.tableRef, version).element(id).map { $0.string("item") == nil } ?? false
    }
}
