import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `StudioStore+Canon.swift` | Studio canon store, proposal transactions and recall counts |

public extension StudioStore {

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
        let (rows, report) = try await DurableFiles.readJSONLReporting(path)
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

    @discardableResult
    @concurrent func appendCanonRow(_ row: StudioCanonRow) async throws -> Bool {
        guard StudioCanonSeat.isAgent(row.decidedBy) else {
            throw StudioCanonError.approvalNotFromAgentSeat(row.decidedBy)
        }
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
        let path = canonPath
        let payload = row.toJSON()
        let proposalID = row.proposalID
        let label = Self.logLabel
        let appended = try await DurableFiles.withFileLock(path) { () async throws -> Bool in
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


    @concurrent func noteRecallPulls(
        titles: [(title: String, creator: String?)],
        now: Date = Date()
    ) async {
        guard !titles.isEmpty else { return }
        let maximumTrackedWorks = 256
        let stamp = NativeTimestampFormat.sixDigitUTCOffset(now)
        do {
            try savedRecalls.edit { file in
                var counts = Self.recallCounts(file)
                var seen = Set<String>()
                for entry in titles {
                    let cleaned = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty else { continue }
                    let key = StudioCanonLaw.workKey(title: cleaned, creator: entry.creator)
                    guard seen.insert(key).inserted else { continue }
                    let (next, overflow) = (counts[key]?.count ?? 0).addingReportingOverflow(1)
                    counts[key] = (overflow ? .max : next, stamp)
                }
                let kept = counts.sorted { $0.value.lastAt > $1.value.lastAt }.prefix(maximumTrackedWorks)
                file = ["works": .object(Dictionary(uniqueKeysWithValues: kept.map { key, row in
                    (key, JSONValue.object(["count": .int(Int64(row.count)), "last_at": .string(row.lastAt)]))
                }))]
            }
        } catch { nativeLog("[StudioCanon] A recall was not counted: %@", error.localizedDescription) }
    }

    @concurrent func recallPullCounts() async throws -> [String: (count: Int, lastAt: String)] {
        Self.recallCounts(try savedRecalls.read())
    }

    private var savedRecalls: Kept<[String: JSONValue]> {
        Kept.at(canonRecallHitsPath, empty: [:], form: .object(pretty: true))
    }

    private static func recallCounts(_ file: [String: JSONValue]) -> [String: (count: Int, lastAt: String)] {
        (file["works"]?.objectValue ?? [:]).compactMapValues { row in
            guard let count = row.objectValue?["count"]?.exactIntegerValue, count >= 0,
                  let lastAt = row.objectValue?["last_at"]?.nonblankString else { return nil }
            return (count, lastAt)
        }
    }
}

public enum StudioCanonError: Error, LocalizedError, Sendable, Equatable {
    case approvalNotFromAgentSeat(String)
    case decisionHasNoLiveTurn
    case missingWorkTitle
    case unknownProposal(String)
    case unreadableHistory

    public var errorDescription: String? {
        switch self {
        case .approvalNotFromAgentSeat(let seat):
            return "studio canon: '\(seat)' is not the agent seat. The canon is the agent's to tend — "
                + "only the agent may promote or demote a work, through studio.canon_resolve. "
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
