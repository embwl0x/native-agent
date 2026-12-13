import MacNerves
import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `StudioCanonTending.swift` | Settle Studio canon cards independently |

public enum StudioCanonTending {
    public static func run(
        dataRoot: URL,
        now: Date = Date(),
        deadlineDate: @Sendable (String) -> Date? = { NativeTimestampFormat.parseISO8601FractionalFirst($0) },
        admitEffects: @Sendable () async throws -> Void,
        decide: @Sendable (JSONValue) async throws -> JSONValue
    ) async throws -> StudioCanonTendingReport {
        let store = StudioStore(dataRoot: dataRoot)
        let (revision, entries) = try await DurableFiles.withFileLock(store.journalPath) {
            (SnapshotTailOpLog.fileStamp(store.journalPath), try await store.journalEntriesIncludingArchive())
        }
        let indexer = try KnowledgeGraphIndexer(
            memorySQLitePath: dataRoot
                .appendingPathComponent("memory/memory.sqlite")
                .standardizedFileURL
        )

        try await admitEffects()
        let (audit, auditReadFailure, auditPersistenceFailure) = await publishAudit(
            entries: entries, indexer: indexer, store: store, revision: revision)

        do {
            let recall = try await store.recallPullCounts()
            let evidence = try await indexer.studioCanonEvidence(entries: entries, recallCounts: recall)
            let membership = try await store.canonMembership()
            try Task.checkCancellation()
            let projection: (drafts: [StudioCanonProposalDraft], nextAt: Date?) = if evidence.isEmpty && membership.isEmpty { ([], nil) } else {
                try await StudioCanonLaw.project(evidence: evidence, membership: membership, now: now, deadlineDate: deadlineDate, decide: decide)
            }
            try Task.checkCancellation()
            let drafts = entries.isEmpty ? [] : projection.drafts
            guard !drafts.isEmpty else {
                return StudioCanonTendingReport(
                    evaluatedWorks: evidence.count,
                    stagedApprovalIDs: [], duplicatesSkipped: 0,
                    nextAt: projection.nextAt, audit: audit,
                    auditReadFailure: auditReadFailure, auditPersistenceFailure: auditPersistenceFailure
                )
            }
            let inbox = ApprovalInbox(root: dataRoot)
            var staged: [String] = []
            var duplicates = 0
            var stagingFailure: String?
            var proposalFailures: [String] = []
            var savedCardGaps: [String] = []
            var stagingCancelled = false
            for draft in drafts {
                do {
                    guard !Task.isCancelled else { stagingCancelled = true; break }
                    let records = try await inbox.list(filter: ApprovalFilter(
                        status: nil, action: StudioCanonProposal.approvalAction
                    ))
                    guard records.filter({ $0.status == "pending" }).count < StudioCanonProposal.pendingProposalCap else { break }
                    let alreadyFiled: Bool
                    do {
                        alreadyFiled = try StudioCanonProposal.isAlreadyFiled(
                            draft: draft, records: records, gaps: &savedCardGaps)
                    } catch {
                        proposalFailures.append("Studio canon proposal blocked for \(draft.key): \(error.localizedDescription). This proposal was not staged.")
                        continue
                    }
                    if alreadyFiled {
                        duplicates += 1
                        continue
                    }
                    guard staged.count < StudioCanonLaw.maximumProposalsPerPass else { break }
                    do { try await admitEffects() }
                    catch is CancellationError { stagingCancelled = true; break }
                    catch {
                        stagingFailure = "Canon admission closed before staging \(draft.key); this and remaining proposals were not staged."
                        break
                    }
                    let record = try await StudioCanonProposal.stage(draft, inbox: inbox)
                    staged.append(record.id)
                } catch is CancellationError { stagingCancelled = true; break }
                catch {
                    stagingFailure = """
                        Studio canon staging stopped for \(draft.key): \(error.localizedDescription). Inspect existing approvals before repeating; \
                        the failed card's write outcome may be unconfirmed.
                        """
                    break
                }
            }
            return StudioCanonTendingReport(
                evaluatedWorks: evidence.count,
                stagedApprovalIDs: staged,
                duplicatesSkipped: duplicates,
                nextAt: projection.nextAt,
                audit: audit,
                auditReadFailure: auditReadFailure, auditPersistenceFailure: auditPersistenceFailure,
                stagingFailure: stagingFailure,
                proposalFailures: proposalFailures, savedCardGaps: savedCardGaps,
                stagingCancelled: stagingCancelled
            )
        } catch {
            if error is CancellationError { throw error }
            let failures = [auditReadFailure, auditPersistenceFailure].compactMap { $0 }
            guard !failures.isEmpty else { throw error }
            throw PersistenceCoreError.ioFailure(([error.localizedDescription] + failures).joined(separator: " "))
        }
    }

    public static func auditHealthPath(dataRoot: URL) -> URL {
        StudioStore(dataRoot: dataRoot).studioRoot
            .appendingPathComponent("journal", isDirectory: true)
            .appendingPathComponent("relation_audit.json")
    }

    static func publishAudit(
        entries: [StudioJournalEntry], indexer: KnowledgeGraphIndexer, store: StudioStore,
        revision: SnapshotTailOpLog.FileStamp?
    ) async -> (StudioRelationAuditReport?, String?, String?) {
        let path = auditHealthPath(dataRoot: store.dataRoot)
        @Sendable func persistenceFailure(_ error: any Error) -> String {
            "Studio relation audit persistence failed at \(path.path): \(error.localizedDescription)"
        }
        do {
            return try await DurableFiles.withFileLock(store.journalPath) {
                guard let revision, let current = SnapshotTailOpLog.fileStamp(store.journalPath) else {
                    throw PersistenceCoreError.ioFailure("Studio journal revision could not be read.")
                }
                guard current == revision else { return (nil, nil, nil) }
                let audit: StudioRelationAuditReport
                let readFailure: String?
                do {
                    audit = try await indexer.auditStudioRelations(entries)
                    readFailure = audit.graphAvailable ? nil : "Studio relation audit unavailable: memory graph does not exist."
                } catch {
                    audit = .unavailable
                    readFailure = "Studio relation audit read failed: \(error.localizedDescription)"
                }
                do {
                    try await recordAudit(audit, failure: readFailure, path: path)
                    return (audit, readFailure, nil)
                } catch {
                    return (nil, readFailure, persistenceFailure(error))
                }
            }
        } catch {
            return (nil, nil, persistenceFailure(error))
        }
    }

    private static func recordAudit(_ report: StudioRelationAuditReport, failure: String?, path: URL) async throws {
        var payload: [String: JSONValue] = ["checked_at": .string(NativeTimestampFormat.sixDigitUTCOffset(Date()))]
        if case .object(let fields) = report.toJSON() {
            for (key, value) in fields { payload[key] = value }
        }
        if let failure { payload["failure"] = .string(failure) }
        if !report.graphAvailable { payload["consistent"] = .null }
        try await DurableFiles.writeJSON(.object(payload), to: path)
        guard report.graphAvailable else { return }
        guard !report.isConsistent else { return }
        nativeLog(
            "[studio] RELATIONS INCONSISTENT — %d relation(s) on the journal have no graph edge "
                + "citing them back. NOT repaired (a repair would invent a claim the agent never made). "
                + "First: %@",
            report.mismatches.count,
            report.mismatches.first.map { "\($0.entryID) \($0.relationKind) → \($0.toWork) (\($0.reason.rawValue))" }
                ?? "-"
        )
    }
}
