import Foundation
import MacNerves
import NativeAgentShared
import Synchronization
// Blueprint: | `InboxSettledRows.swift` | A settled Inbox card's drawn row, kept until its matter, its approval record or the day its clock words are told by changes |

enum InboxSettledRows {
    private struct Kept {
        let day: Date
        let matter: Experience
        let approval: ApprovalRecord?
        let row: PartFace.Row
    }

    private static let rows = Mutex<[String: Kept]>([:])

    static func row(_ matter: Experience, _ approval: ApprovalRecord?, root: URL, on day: Date) -> PartFace.Row? {
        guard let kept = rows.withLock({ $0[root.path + "#" + matter.id] }), kept.day == day, kept.matter == matter, kept.approval == approval else {
            return nil
        }
        return kept.row
    }

    static func keep(_ row: PartFace.Row, _ matter: Experience, _ approval: ApprovalRecord?, root: URL, on day: Date) {
        rows.withLock { $0[root.path + "#" + matter.id] = Kept(day: day, matter: matter, approval: approval, row: row) }
    }
}
