import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `NativeAgentScheduledProactiveScan.swift` | Checked source opportunities, a waiting approval named by its own reference and forgotten once it stops waiting, each with the agents it came from; ProactiveScanArguments owns admission and execution |

public enum NativeAgentScheduledProactiveScan {
    public struct Opportunity: Sendable, Equatable {
        public let id: String
        public let title: String
        public let summary: String
        public let detail: String
        public let score: Double
        public let peers: [String]
        public let elevated: [String]
    }


    static let deskOpportunityStatuses: Set<DeskStatus> = [.now, .next]

    public static func evaluate(
        dataRoot: URL,
        payload: [String: JSONValue],
        seen: [String],
        now: Date = Date()
    ) async throws -> (surfaced: [Opportunity], seen: [String]) {
        let arguments = try ProactiveScanArguments(payload)
        let limit = arguments.limit
        let surfaceLimit = arguments.surfaceLimit
        guard surfaceLimit > 0 else {
            return ([], seen)
        }

        let waiting = await WaitingList.at(dataRoot).refresh()
        _ = try waiting.approvals.get()
        let blockers = waiting.face.matters.filter { $0.kind == .approval }.map { (id: stableID(kind: blockerKind, seed: $0.ref), approval: $0) }
        let waitingIDs = Set(blockers.map(\.id))
        let remembered = seen.filter { !$0.hasPrefix("opp-approval_") || waitingIDs.contains($0) }

        let deskStaleDays = arguments.staleDays
        let deskItems = try await DeskStore(dataRoot: dataRoot).liveState().items

        let surfacedIDs = Set(remembered)
        var live = blockers.filter { !surfacedIDs.contains($0.id) }
            .min { ($0.approval.since, $0.approval.ref) < ($1.approval.since, $1.approval.ref) }
            .map { [blocked(by: $0.approval, id: $0.id)] } ?? []
        live.append(contentsOf: deskOpportunities(
            items: deskItems,
            staleDays: deskStaleDays,
            now: now
        ))
        let eligible = latestByID(live)
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.title < rhs.title
            }
        let surfaced = eligible
            .filter { !surfacedIDs.contains($0.id) }
            .prefix(limit)
            .prefix(surfaceLimit)

        return (Array(surfaced), remembered)
    }

    private static let blockerKind = "approval_waiting"

    private static func blocked(by approval: WaitingMatter, id: String) -> Opportunity {
        Opportunity(
            id: id,
            title: approval.title,
            summary: "Approval \(approval.ref) is waiting on the user. Its card already asks; do not ask again.",
            detail: approval.since.isEmpty ? "" : "Asked \(approval.since).",
            score: 0.72,
            peers: approval.sources,
            elevated: []
        )
    }

    static func deskOpportunities(
        items: [DeskItem],
        staleDays: Int,
        now: Date
    ) -> [Opportunity] {
        let cutoff = now.addingTimeInterval(-Double(staleDays) * 86_400)
        return items.compactMap { item -> Opportunity? in
            guard deskOpportunityStatuses.contains(item.status), !item.status.isTerminal else { return nil }
            guard !item.isPursuit else { return nil }
            guard !DeskSequencing.isDeferred(item, now: now) else { return nil }
            guard let updated = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(item.updatedAt), updated < cutoff else { return nil }

            let project = item.project.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let label = project.isEmpty ? title : "\(project) · \(title)"
            let since = staleSinceLabel(updated, now: now)
            let days = max(staleDays, Int(now.timeIntervalSince(updated) / 86_400))

            let id = stableID(kind: "desk_stale", seed: "\(item.handle)|\(item.updatedAt)")
            return Opportunity(
                id: id,
                title: label,
                summary: "\(label) hasn't moved since \(since) — still the right next thing?",
                detail: """
                    This item is marked \(item.status.rawValue) and its last update was \(item.updatedAt) (\(days) day(s) ago). If it is still \
                    the next thing, it needs a step; if it is not, it should move off now/next.
                    """,
                score: 0.66,
                peers: item.step?.peers ?? [],
                elevated: item.step?.elevated ?? []
            )
        }
    }

    static func staleSinceLabel(_ updated: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        if now.timeIntervalSince(updated) < 7 * 86_400 {
            formatter.dateFormat = "EEEE"
        } else {
            formatter.dateFormat = "MMMM d"
        }
        return formatter.string(from: updated)
    }

    private static func latestByID(_ opportunities: [Opportunity]) -> [Opportunity] {
        var order: [String] = []
        var latest: [String: Opportunity] = [:]
        for opportunity in opportunities {
            if latest[opportunity.id] == nil { order.append(opportunity.id) }
            latest[opportunity.id] = opportunity
        }
        return order.compactMap { latest[$0] }
    }

    private static func sourceComponent(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\n", with: " ")
        return String((cleaned.isEmpty ? "unknown" : cleaned).prefix(120))
    }

    private static func stableID(kind: String, seed: String) -> String {
        let digest = SHA256Hex.of(utf8: "\(kind):\(seed)")
            .prefix(12)
        return "opp-\(sourceComponent(kind))-\(digest)"
    }
}
