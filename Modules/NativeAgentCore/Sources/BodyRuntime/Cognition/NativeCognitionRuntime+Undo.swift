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
    ) async throws -> QuietMindOutcome {
        await bootstrap()
        let key = item?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            let entries = await substrate.undoSnapshot().reversed().map { entry in
                NudgeEntry(item: entry.key, what: entry.what, at: NativeTimestampFormat.plainZulu(entry.at))
            }
            return try UndoAnswer(detail: entries.isEmpty ? "Nothing of yours to undo." : "Pass one item to undo it.",
                undoable: Array(entries), item: nil).outcome()
        }
        switch await substrate.undoUpdate(key: key, seat: seat) {
        case .undone(let what):
            scheduleDirtyMicrocycle(reason: "mind_undo")
            publishRuntimeChange(reason: "mind:undo")
            return try UndoAnswer(detail: "Undone: \(what). Nothing else changed.", undoable: nil, item: key).outcome()
        case .refused(let reason, let current):
            return (false, "Not undone: \(reason).", ["item": .string(key), "current": current])
        }
    }
}

struct NudgeEntry: DoorThing {
    static let kind = "nudge"
    static let identity = "item"

    let item: String
    let what: String
    let at: String
}

struct UndoAnswer: DoorAnswer {
    let detail: String
    let undoable: [NudgeEntry]?
    let item: String?
}
