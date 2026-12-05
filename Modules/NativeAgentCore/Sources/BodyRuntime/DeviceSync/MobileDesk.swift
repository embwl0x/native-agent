import Foundation
import NativeAgentShared
import DeskCore
import SenseCore
// Blueprint: | `MobileDesk.swift` | Desk rows, current Table drawings and checked phone projection. |

enum MobileDesk {
    static let maximumRows = MobileDeskProjectionBounds.maximumRows
    static let maximumNotesPerItem = 5
    static let maximumEncodedBytes = 512 * 1024

    static func data(from items: [DeskItem], evidence: [DeskExecutionEvidence], encoder: JSONEncoder) throws -> (data: Data, included: Int) {
        let latest = Dictionary(grouping: evidence.compactMap { row in
            row.deskHandle.map { ($0, row) }
        }, by: { $0.0 }).compactMapValues {
            $0.map(\.1).max { ($0.updatedAt ?? "") < ($1.updatedAt ?? "") }
        }
        let records = items.sorted {
            if $0.status.isTerminal != $1.status.isTerminal { return !$0.status.isTerminal }
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }.prefix(maximumRows).map { item in
            MobileDeskItem(
                handle: item.handle,
                alias: item.alias,
                parent: item.parent,
                kind: item.kind.rawValue,
                status: item.status.rawValue,
                project: String(item.project.prefix(200)),
                title: String(item.title.prefix(500)),
                summary: item.summary.map {
                    MobileDeskProjectionBounds.clipped(
                        $0, to: MobileDeskProjectionBounds.maximumSummaryCharacters)
                },
                openedAt: item.openedAt,
                updatedAt: item.updatedAt,
                closedAt: item.closedAt,
                pinned: item.pinned,
                blockedReason: item.blockedReason.map { String($0.prefix(1_000)) },
                waitingOn: item.waitingOn.map { String($0.prefix(200)) },
                blockedOn: Array(item.blockedOn.prefix(25)),
                deferUntil: item.deferUntil,
                origin: item.origin.rawValue,
                requiresOwnerInput: item.requiresOwnerInput,
                recentNotes: item.notes.suffix(maximumNotesPerItem).map {
                    MobileDeskNote(
                        timestamp: $0.ts,
                        text: MobileDeskProjectionBounds.clipped(
                            $0.text, to: MobileDeskProjectionBounds.maximumNoteCharacters))
                },
                executionEvidence: latest[item.handle]
            )
        }
        return try EncodedPrefix.largestPrefix(
            count: records.count, maximumEncodedBytes: maximumEncodedBytes
        ) { try encoder.encode(Array(records.prefix($0))) }
    }
}
