import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+TrustDecisions.swift` | One reading of a kept Trust decision for the security log and what needed the user's approval: the verdict, why, the card it filed or stood on with its answer and outcome, and an exact replay's first sender and door; read a page at a time |

extension NativeAgentEngine {
    static let trustPage = 10
    static let trustCollectionRevision = "kept"

    func trustDecisions(_ item: String, only verdicts: [SecurityToolDecision]? = nil, request: FaceReadRequest,
                        empty: String) async throws -> PartFace.Section {
        let place = try Self.trustPlace(request)
        var details: [ExperienceStore.Detail] = []
        for verdict in verdicts.map({ $0.map(Optional.some) }) ?? [nil] {
            var query = ExperienceStore.DetailQuery(kinds: ["consent"], before: place?.id, limit: Self.trustPage + 1, newestFirst: true)
            if let verdict { query.holding = ["$.decision": "\"" + verdict.rawValue + "\""] }
            details += try await ExperienceStore.at(dataRoot).details(query)
        }
        details.sort { $0.seq > $1.seq }
        let page = details.prefix(Self.trustPage), shown = (place?.shown ?? 0) + page.count
        let cards = Dictionary(try await ApprovalInbox(root: dataRoot).list(filter: .all).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = page.map { detail in
            (try? Self.trustDecision(detail, item: item, cards: cards))
                ?? .init(id: item + ".unread.\(detail.seq)", title: "An entry I couldn't read", at: NativeTimestampFormat.plainZulu(detail.at), tone: .failed)
        }
        let more = details.count > page.count ? page.last.map { PartFace.More(next: "\($0.seq):\(shown)", revision: Self.trustCollectionRevision) } : nil
        return .init(id: item, style: .timeline, footer: shown == 0 ? empty : more == nil ? nil : "Showing the latest \(shown).",
                     rows: rows, more: more, revision: Self.trustCollectionRevision)
    }

    static func trustPlace(_ request: FaceReadRequest) throws -> (id: Int64, shown: Int)? {
        guard let cursor = request.cursor else { return nil }
        let parts = cursor.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let id = Int64(parts[0]), let shown = Int(parts[1]),
              (0...(Int.max - trustPage)).contains(shown) else {
            throw PartCallError(code: "invalid_cursor", message: "That place isn't in this list; read it again.")
        }
        return (id, shown)
    }

    private static func trustDecision(_ detail: ExperienceStore.Detail, item: String, cards: [String: ApprovalRecord]) throws -> PartFace.Row {
        let row = try JSONValue.parse(detail.row), receipt = try SecurityCenter.receiptSummary(row), fields = row.objectValue ?? [:]
        func reason(_ code: String, _ standing: String) -> String? {
            fields[code]?.stringValue.flatMap(SecurityWhy.init(rawValue:))?.sentence(standing: fields[standing]?.stringValue)
        }
        let why = fields["why"]?.stringValue.flatMap(SecurityWhy.init(rawValue:))
        let named = fields["card"]?.stringValue, card = named.flatMap { cards[$0] }
        var words = [reason("why", "autonomy_reason"), reason("overruled", "overruled_standing").map { "Without that: " + $0 }]
        if fields["card_unavailable"] == .bool(true) { words.append("No card could be opened for it.") }
        else if named != nil, card == nil { words.append("Its card is no longer kept.") }
        else if let card, receipt.decision == .ask { words.append(answer(to: card)) }
        else if let card, why == .yourCard { words.append(outcome(of: card)) }
        if let replay = fields["origin"]?.objectValue?["replay"]?.objectValue {
            let doors = ["mac": "on this Mac", "phone": "on your iPhone", "telegram": "in Telegram"]
            let sent = ["chat": "this Mac", "ios": "your iPhone", "telegram": "Telegram", "slack": "Slack"][receipt.surface] ?? receipt.surface
            words.append("First sent from \(sent), "
                + (replay["decided_at"]?.stringValue.flatMap { doors[$0] }.map { "decided \($0), " } ?? "") + "run exactly as its card showed it.")
        }
        let verdict = switch receipt.decision {
        case .allow: "Allowed"
        case .ask: "Needed your approval"
        case .block: "Blocked"
        }
        let line = words.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        return .init(id: item + "." + receipt.id, title: ApprovalWords.act(tool: receipt.tool, input: fields["input_preview"]),
                     detail: line.isEmpty ? nil : line, value: verdict, at: receipt.at, open: card.map { "approval:" + $0.id })
    }

    private static func answer(to card: ApprovalRecord) -> String {
        switch card.approvalDecision {
        case nil: "Its card waits for your answer."
        case .denied: "Its card was declined."
        case .canceled where card.replacedBy != nil: "It was asked again on a newer card."
        case .canceled: card.takenBackWords ?? "You decided it in your own words."
        case .approved: "Its card was approved\(card.scope == "task" ? " for the task" : ""). " + outcome(of: card)
        }
    }

    private static func outcome(of card: ApprovalRecord) -> String {
        card.outcomeUnconfirmed ? "What came of it is unconfirmed."
            : card.executedAction == nil ? "Nothing has come back from it yet." : "Outcome: \(card.executionResultClass.receipt.label)."
    }
}
