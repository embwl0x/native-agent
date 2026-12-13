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

    func impl_memory_proposals_pending(input: MemoryProposalsPendingArgs, surface: String) async throws -> JSONValue {
        let status = input.status
        let limit = min(50, max(1, input.limit ?? Self.maxPendingProposalsListed))
        let listed = try await memoryV2.listProposals(status: status.rawValue)
        let all = listed.filter {
            Self.permitsProposalDisclosure($0, surface: surface, persona: nil)
                && (status == .rejected || Self.awaitsReview($0))
        }
        let rows: [JSONValue] = all
            .sorted { ($0.resolvedAt ?? $0.createdAt) > ($1.resolvedAt ?? $1.createdAt) }
            .prefix(limit)
            .map { proposal in
                var row: [String: JSONValue] = [
                    "id": .string(proposal.id),
                    "staged_at": .string(proposal.createdAt),
                    "content": .string(proposal.content),
                ]
                if let kind = proposal.metadata?.objectValue?["kind"]?.stringValue { row["kind"] = .string(kind) }
                if status == .rejected {
                    if let at = proposal.resolvedAt { row["rejected_at"] = .string(at) }
                    if let why = proposal.rejectionReason { row["reason"] = .string(why) }
                }
                return .object(row)
            }
        let recovery = await MemoryRecoveryReadout.afterTurnRecovery(dataRoot: dataRoot)
        return .object([
            "status": .string("ok"),
            "proposals": .array(rows),
            "count": .int(Int64(rows.count)),
            "total_\(status.rawValue)": .int(Int64(all.count)),
            "proposals_total": .int(Int64(all.count)),
            "has_more": .bool(rows.count < all.count),
            "after_turn_memory": .object([
                "status": .string(recovery.status),
                "owed_count": recovery.owedCount.map { .int(Int64($0)) } ?? .null,
                "detail": .array(recovery.lines.map(JSONValue.string)),
            ]),
        ])
    }

    func impl_memory_proposal_review(turn: Turn, invocation: ChatToolInvocation, input: MemoryProposalReviewArgs, surface: String) async throws -> JSONValue {
        let id = input.id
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
            return .object([
                "status": .string("ok"),
                "decision": .string(input.decision.rawValue),
                "id": .string(id),
            ])
        case .accept:
            let record = try await memoryV2.acceptProposal(id: id,
                context: .init(turn: turn, senseReads: invocation.senseRead?.senseReads ?? invocation.senseReads, telling: nil))
            return .object([
                "status": .string("ok"),
                "decision": .string(input.decision.rawValue),
                "id": .string(record.id),
                "content": .string(record.text),
            ])
        }
    }
}
