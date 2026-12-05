import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `WorkOverviewRead+Today.swift` | Select Today approvals, Desk counts and conversations |

extension WorkOverviewRead {
    static let sessionsScanned = 8

    public static func waitingApprovals(_ approvals: [ApprovalRecord]) -> [ApprovalRecord] {
        approvals.filter { OwnerAttentionPolicy.approvalWaits(status: $0.status, agentOwned: $0.isAgentsOwnDecision) }
    }

    public static func waitingOnDesk(total: Int?, approvals: Int) -> Int {
        max(0, (total ?? 0) - approvals)
    }

    public static func waitingDeskInput(count: Int, split: (items: Int, notes: Int)?) -> JSONValue {
        .object(["mode": .string("waiting"), "count": .int(Int64(count)), "countWord": .string(DeskPageWords.spelledLower(count)),
            "split": split.map { .object(["items": .int(Int64($0.items)), "notes": .int(Int64($0.notes)),
                "itemsWord": .string(DeskPageWords.spelledLower($0.items)), "notesWord": .string(DeskPageWords.spelledLower($0.notes))]) } ?? .null])
    }

    public static func waitingSplit(kinds: [WorkOverviewReference.Kind: Int]?, onDesk: Int) -> (items: Int, notes: Int)? {
        guard let kinds else { return nil }
        let items = kinds[.desk] ?? 0, notes = kinds[.inbox] ?? 0
        return items + notes == onDesk ? (items, notes) : nil
    }

    static func conversationSurfaces(_ sessions: [NativeAgentShared.ChatSession],
                                     openingLines: [String: ChatShellOpeningLine.OpeningLine]) -> [String: String] {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        return Dictionary(sessions.filter {
            guard ($0.messageCount ?? 0) > 0,
                  let at = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst($0.updatedAt ?? $0.createdAt),
                  calendar.isDate(at, inSameDayAs: now) else { return false }
            return !ChatShellConversationRow.isWorking($0) && !ChatShellConversationRow.isAgentOwn($0, reading: openingLines)
        }
            .map { ($0.id, ChatShellConversationRow.surface(for: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    static func todaySessionIDs(_ sessions: [NativeAgentShared.ChatSession]) -> [String] {
        sessions
            .filter { $0.archived != true }
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
            .prefix(WorkOverviewRead.sessionsScanned)
            .map(\.id)
    }

}
