import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `ToolDispatcher+MemoryProposalReview.swift` | `ToolDispatcher`: `impl_memory_proposals_pending`, `impl_memory_proposal_review` |

extension ToolDispatcher {

    enum ProposalReviewDecision: String, CaseIterable, Sendable {
        case accept, reject
    }

    enum ProposalListStatus: String, CaseIterable, Sendable {
        case pending, rejected
    }

    static let maxPendingProposalsListed = 10

    private static func awaitsReview(_ proposal: ProposalRecord) -> Bool {
        MemoryStore.awaitsReview(content: proposal.content, metadata: proposal.metadata)
    }

    private static func permitsProposalDisclosure(_ proposal: ProposalRecord, surface: String, persona: String?) -> Bool {
        MemoryRecordDisclosurePolicy.classify(
            personaID: proposal.personaId, status: "active", lifecycle: nil,
            tags: nil, metadata: proposal.metadata
        )?.permits(surface: surface, personaID: persona) == true
    }

    func impl_memory_proposals_pending(input: MemoryProposalsPendingArgs, surface: String, reach: Reach) async throws -> JSONValue {
        let status = input.status
        let limit = reach.rows(input.limit, usual: Self.maxPendingProposalsListed, most: 50)
        let listed = try await memoryV2.listProposals(status: status.rawValue)
        let all = listed.filter {
            Self.permitsProposalDisclosure($0, surface: surface, persona: nil)
                && (status == .rejected || Self.awaitsReview($0))
        }
        var spent = 0
        let newest = all.sorted { ($0.resolvedAt ?? $0.createdAt) > ($1.resolvedAt ?? $1.createdAt) }.prefix(limit)
        let rows: [MemoryProposalEntry] = try reach.told(newest, spent: &spent) { proposal in
            MemoryProposalEntry(id: proposal.id, text: proposal.wording, kind: proposal.metadata?.objectValue?["kind"]?.stringValue,
                stagedAt: proposal.createdAt, closeRejection: proposal.metadata?.objectValue?[MemoryStorage.closeRejectionKey]?.stringValue,
                rejectedAt: status == .rejected ? proposal.resolvedAt : nil, reason: status == .rejected ? proposal.rejectionReason : nil)
        }
        let recovery = await MemoryRecoveryReadout.afterTurnRecovery(dataRoot: dataRoot)
        return try MemoryProposalsAnswer(proposals: rows, count: rows.count, total: all.count, hasMore: rows.count < all.count,
            afterTurnMemory: .init(status: recovery.status, owedCount: recovery.owedCount, detail: recovery.lines)).answer(status: "ok")
    }

    func impl_memory_proposal_review(turn: Turn, invocation: ChatToolInvocation, input: MemoryProposalReviewArgs, surface: String) async throws -> JSONValue {
        let id = input.id.id
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            return .object([
                "status": .string("refused"),
                "reason": .string("memory_proposal_review needs the proposal 'id' from memory_proposals_pending."),
            ])
        }
        let reason = (input.reason?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }

        let pending = try await memoryV2.listProposals(status: ProposalListStatus.pending.rawValue)
        guard let proposal = pending.first(where: { $0.id == id && Self.awaitsReview($0) }) else {
            return .object([
                "status": .string("failed"),
                "reason": .string("No proposal with that id is waiting on review. Pull memory_proposals_pending for the current list."),
            ])
        }
        guard Self.permitsProposalDisclosure(proposal, surface: surface,
            persona: nil) else {
            return .object([
                "status": .string("refused"),
                "reason": .string("This proposal is not available on this surface; nothing changed."),
            ])
        }

        switch input.decision {
        case .reject:
            _ = try await memoryV2.rejectProposal(id: id, reason: reason)
            return try ProposalDecision(decision: input.decision.rawValue, id: id, text: nil).answer(status: "ok")
        case .accept:
            let record = try await memoryV2.acceptProposal(id: id,
                context: .init(turn: turn, senseReads: invocation.senseRead?.senseReads ?? invocation.senseReads, telling: nil))
            return try ProposalDecision(decision: input.decision.rawValue, id: record.id, text: record.wording).answer(status: "ok")
        }
    }
}
