import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Undo.swift` | Admit undo and return its checked receipt |

extension NativeCognitionRuntime {
    public func undo(
        item: String?,
        seat: StudioCanonTurnProvenance
    ) async -> (ok: Bool, detail: String, fields: [String: JSONValue]) {
        await bootstrap()
        let key = item?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            let entries = await substrate.undoSnapshot().reversed().map { entry -> JSONValue in
                .object(["item": .string(entry.key), "what": .string(entry.what),
                         "at": .string(ISO8601DateFormatter().string(from: entry.at))])
            }
            return (true, entries.isEmpty ? "Nothing of yours to undo." : "Pass one item to undo it.",
                    ["undoable": .array(Array(entries))])
        }
        switch await substrate.undoUpdate(key: key, seat: seat) {
        case .undone(let what):
            scheduleDirtyMicrocycle(reason: "mind_undo")
            publishRuntimeChange(reason: "mind:undo")
            return (true, "Undone: \(what). Nothing else changed.", ["item": .string(key)])
        case .refused(let reason, let current):
            return (false, "Not undone: \(reason).", ["item": .string(key), "current": current])
        }
    }
}
