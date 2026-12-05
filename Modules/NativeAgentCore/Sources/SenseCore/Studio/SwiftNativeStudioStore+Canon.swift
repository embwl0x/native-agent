import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftNativeStudioStore+Canon.swift` | Studio canon store, proposal transactions and recall counts |

public extension SwiftNativeStudioStore {

    var canonDirectory: URL {
        studioRoot.appendingPathComponent("canon", isDirectory: true)
    }

    var canonPath: URL {
        canonDirectory.appendingPathComponent("canon.jsonl")
    }

    var canonRecallHitsPath: URL {
        canonDirectory.appendingPathComponent("recall_hits.json")
    }

    func readCanon() async throws -> [StudioCanonRow] {
        try await Self.readCanon(at: canonPath)
    }

    @concurrent private static func readCanon(at path: URL) async throws -> [StudioCanonRow] {
        let (rows, report) = try await SwiftNativePersistenceCore.readJSONLReporting(path)
        let decoded = rows.compactMap { StudioCanonRow.fromJSON($0) }
        guard report.malformedLineCount == 0, !report.trailingPartialLine,
              decoded.count == rows.count else {
            throw StudioCanonError.unreadableHistory
        }
        return decoded
    }

    func canonMembership() async throws -> [String: StudioCanonMember] {
        StudioCanonLaw.membership(from: try await readCanon())
    }

    /// Deduplicate by proposal ID across interrupted resolution; enforce agent-only authority at the final disk boundary.
    @discardableResult
    @concurrent func appendCanonRow(_ row: StudioCanonRow) async throws -> Bool {
        guard StudioCanonSeat.isAgent(row.decidedBy) else {
            throw StudioCanonError.approvalNotFromAgentSeat(row.decidedBy)
        }
        // Require decision provenance here so no caller can bypass the live-turn gate.
        guard StudioCanonTurnProvenance(
            surface: row.decidedOnSurface, turnID: row.decidedInTurn
        ).isComplete else {
            throw StudioCanonError.decisionHasNoLiveTurn
        }
        guard !row.workTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StudioCanonError.missingWorkTitle
        }
        guard StudioCanonRow.fromJSON(row.toJSON()) != nil else { throw StudioCanonError.unreadableHistory }
        try FileManager.default.createDirectory(
            at: canonDirectory, withIntermediateDirectories: true
        )
        // Proposal-id deduplication and append share one flock, including replayed decisions.
        let path = canonPath
        let payload = row.toJSON()
        let proposalID = row.proposalID
        let label = Self.logLabel
        let appended = try await SwiftNativePersistenceCore.withFileLock(path) { () async throws -> Bool in
            let existing: [StudioCanonRow]
            do { existing = try await Self.readCanon(at: path) }
            catch {
                nativeLog("[StudioCanon] Append deferred: %@", error.localizedDescription)
                throw error
            }
            guard !existing.contains(where: { $0.proposalID == proposalID }) else { return false }
            try await appendPathOwnedJSONL(
                payload,
                to: path,
                logLabel: label,
                durable: true
            )
            return true
        }
        if appended {
            await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
                namespace: "studio", stableID: "canon", operation: .changed,
                canonicalLocator: path.standardizedFileURL.path,
                reason: "studio_canon_membership_changed"
            ))
        }
        return appended
    }


    /// Count works actually returned by live-turn recall as native evidence for the editable canon policy. Bound to maximumTrackedWorks keys by evicting the
    /// least recently pulled; no preference or decay.
    @concurrent func noteRecallPulls(
        titles: [(title: String, creator: String?)],
        now: Date = Date()
    ) async -> JSONValue? {
        guard !titles.isEmpty else { return nil }
        let maximumTrackedWorks = 256
        let stamp = NativeTimestampFormat.sixDigitUTCOffset(now)
        let path = canonRecallHitsPath
        return await settle { () async -> JSONValue? in
            var committed = false
            do {
                try FileManager.default.createDirectory(at: canonDirectory, withIntermediateDirectories: true)
                try await SwiftNativePersistenceCore.withFileLock(path) {
                    let current = try Self.readRecallCounter(at: path)
                    let counts = try Self.checkedRecallCounts(current)
                    guard case .object(let obj) = current, case .object(var table)? = obj["works"] else {
                        throw StudioCanonError.unavailableRecallCounts
                    }
                    var seen = Set<String>()
                    for entry in titles {
                        let cleaned = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { continue }
                        let key = StudioCanonLaw.workKey(title: cleaned, creator: entry.creator)
                        guard seen.insert(key).inserted else { continue }
                        let count = Int64(counts[key]?.count ?? 0) // This key has never been pulled when absent.
                        let (next, overflow) = count.addingReportingOverflow(1)
                        guard !overflow else { throw StudioCanonError.unavailableRecallCounts }
                        let row: [String: JSONValue] = [
                            "count": .int(next),
                            "last_at": .string(stamp),
                        ]
                        table[key] = .object(row)
                    }
                    if table.count > maximumTrackedWorks {
                        let updated = try Self.checkedRecallCounts(.object(["works": .object(table)]))
                        let keep = Set(updated.sorted { $0.value.lastAt > $1.value.lastAt }.prefix(maximumTrackedWorks).map(\.key))
                        table = table.filter { keep.contains($0.key) }
                    }
                    try await SwiftNativePersistenceCore.writeJSON(
                        .object(["works": .object(table)]),
                        to: path
                    )
                }
                committed = true
                try await requireRecallCountingAvailable()
                return nil
            } catch {
                let words = "Recall returned its entries, but production-pull counting at \(path.path) is unavailable: \(error.localizedDescription). "
                    + (committed ? "This pull was counted; earlier counting remains unreconciled. Pull at " : "Unconfirmed pull at ")
                    + "\(stamp) for work keys: "
                    + titles.map { StudioCanonLaw.workKey(title: $0.title, creator: $0.creator) }.joined(separator: ", ")
                let instruction = ToolFailureError.fileRepairInstruction(path,
                    shape: """
                        Reconcile the unconfirmed pull in this repair's evidence against the existing counter before restoring counting; a later successful pull \
                        cannot prove this one was counted. Do not repeat the completed recall.
                        """)
                if !committed {
                    let operation = Self.recallCountingOperation
                    let debt = ExperienceStore.record(dataRoot, "repair:" + operation) { store in
                        try await RepairOwed.owe(store, id: "studio-recall-count:" + UUID().uuidString,
                            kind: .act, evidence: [.init(source: "studio/canon/recall_hits.json", id: stamp)],
                            operation: operation, owner: path.path, words: words, tap: path.path)
                        if let open = try await RepairOwed.openDebt(store, operation: operation, owner: path.path) {
                            // Repeated failures share one debt, but every pull keeps its exact timestamp, works and cause for reconciliation.
                            try await store.append([.claim(.init(claim: words, evidence: []))], to: open.id)
                        }
                    }
                    await debt.value
                }
                return .object(["status": .string("unavailable"), "reason": .string(words),
                    "remedy": Repair.remedy(owner: path.path, nextCall: nil, tap: path.path, instruction: instruction)])
            }
        }
    }

    private static var recallCountingOperation: String { "studio.recall_counting" }

    private func requireRecallCountingAvailable() async throws {
        let experiences = try await ExperienceStore.at(dataRoot).projection()
        if let owed = experiences.first(where: { RepairOwed.isOwed($0)
            && RepairDebt($0).matches(operation: Self.recallCountingOperation, owner: canonRecallHitsPath.path) }) {
            throw StudioCanonError.recallCountingRepairOwed(owed.id)
        }
    }

    @concurrent func recallPullCounts() async throws -> [String: (count: Int, lastAt: String)] {
        // An existing failed pull is evidence the counter is incomplete, even when its older bytes still decode. Never read that as zero/fewer pulls.
        try await requireRecallCountingAvailable()
        let value = try Self.readRecallCounter(at: canonRecallHitsPath)
        return try Self.checkedRecallCounts(value)
    }

    private static func readRecallCounter(at path: URL) throws -> JSONValue {
        do { return try JSONValue.parse(Data(contentsOf: path)) }
        catch CocoaError.fileReadNoSuchFile { return .object(["works": .object([:])]) }
    }

    private static func checkedRecallCounts(_ value: JSONValue) throws -> [String: (count: Int, lastAt: String)] {
        guard case .object(let obj) = value else { throw StudioCanonError.unavailableRecallCounts }
        guard case .object(let works)? = obj["works"] else { throw StudioCanonError.unavailableRecallCounts }
        var result: [String: (count: Int, lastAt: String)] = [:]
        for (key, row) in works {
            guard case .object(let fields) = row,
                  case .int(let value)? = fields["count"], value >= 0,
                  let count = Int(exactly: value),
                  case .string(let lastAt)? = fields["last_at"], !lastAt.isEmpty else {
                throw StudioCanonError.unavailableRecallCounts
            }
            result[key] = (count, lastAt)
        }
        return result
    }
}

public enum StudioCanonError: Error, LocalizedError, Sendable, Equatable {
    case approvalNotFromAgentSeat(String)
    case decisionHasNoLiveTurn
    case missingWorkTitle
    case unknownProposal(String)
    case unreadableHistory
    case unavailableRecallCounts
    case recallCountingRepairOwed(String)

    public var errorDescription: String? {
        switch self {
        case .recallCountingRepairOwed(let id):
            return """
                studio canon: production-pull counting has unconfirmed evidence in Experience \(id); reconcile that repair before treating the stored counts \
                as complete. A later successful pull cannot settle it.
                """
        case .unavailableRecallCounts:
            return "studio canon: recall counts are invalid or exhausted; counting is unavailable and stored bytes were preserved."
        case .approvalNotFromAgentSeat(let seat):
            return "studio canon: '\(seat)' is not the agent seat. The canon is the agent's to tend — "
                + "only the agent may promote or demote a work, through studio_canon_resolve. "
                + "Nothing was written."
        case .decisionHasNoLiveTurn:
            return "studio canon: a canon decision has to be made IN a turn — yours, on a local "
                + "surface, live. This call did not come from one (a bridge call, an "
                + "approval replay, or a background pass), so the seat cannot be established "
                + "and nothing was written. Decide it in chat."
        case .unreadableHistory:
            return "studio canon: history is unreadable; retry after it can be read. Nothing was written."
        case .missingWorkTitle:
            return "studio canon: a canon row needs the work's title."
        case .unknownProposal(let id):
            return "studio canon: no pending canon proposal with id '\(id)'."
        }
    }
}
