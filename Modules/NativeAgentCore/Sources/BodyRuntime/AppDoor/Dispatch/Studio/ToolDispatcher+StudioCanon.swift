import MacNerves
import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `ToolDispatcher+StudioCanon.swift` | `ToolDispatcher`, `impl_studio_canon`, `impl_studio_canon_resolve`; live-turn resolution |

extension ToolDispatcher {
    func impl_studio_canon(input: StudioCanonArgs) async throws -> JSONValue {
        let store = studioStore()
        let rows: [StudioCanonRow]
        do {
            rows = try await store.readCanon()
        } catch {
            return .object([
                "status": .string("error"),
                "message": .string("The canon could not be read. Its file has been left unchanged."),
            ])
        }
        let membership = StudioCanonLaw.membership(from: rows)
        func works(_ standing: StudioCanonStanding) -> [CanonWork] {
            membership.values.filter { $0.standing == standing }.sorted { $0.workTitle < $1.workTitle }.map {
                CanonWork(title: $0.workTitle, creator: $0.workCreator.flatMap { $0.isEmpty ? nil : $0 }, since: $0.since, evidenceEntryIds: $0.evidenceEntryIDs)
            }
        }
        var reading = CanonReading(canon: works(.canon), antiCanon: works(.antiCanon), decidedRows: rows.count)
        if input.includeProposals ?? true {
            let pending = await StudioCanonChoices.read(dataRoot: dataRoot)
            if let failure = pending.failure {
                return try reading.answer(status: "failed", ["reason": .string(failure)])
            }
            reading.pendingProposals = pending.proposals
            if reading.pendingProposals?.isEmpty == false { reading.note = StudioCanonChoices.decision }
        }
        return try reading.answer(status: "ok")
    }

    func impl_studio_canon_resolve(turn: Turn,
        input: StudioCanonResolveArgs,
        surface: String
    ) async throws -> JSONValue {
        let provenance: StudioCanonTurnProvenance
        switch StudioCanonSeatGate.liveTurnProvenance(turn: turn, dispatchSurface: surface) {
        case .success(let value):
            provenance = value
        case .failure(let refusal):
            return .object([
                "status": .string("refused"),
                "reason": .string(
                    "studio.canon_resolve: \(refusal.spoken). Only I decide my canon in a live turn. Nothing was written."
                ),
                "refusal": .string(refusal.rawValue),
            ])
        }
        let proposalID = input.proposalID
        let decisionRaw = (nonblankDoorText(input.decision) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let decision: ApprovalDecision
        switch decisionRaw {
        case "approve", "approved": decision = .approved
        case "deny", "denied", "reject": decision = .denied
        default:
            throw AutonomyGateError.toolDenied(
                reason: "studio.canon_resolve: decision must be approve or deny."
            )
        }
        var standing = StudioCanonStanding.canon
        if let raw = input.standing?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
            guard let parsed = StudioCanonStanding(rawValue: raw) else {
                return .object([
                    "status": .string("refused"),
                    "reason": .string(
                        "studio.canon_resolve: standing must be canon or anti_canon."
                    ),
                ])
            }
            standing = parsed
        }
        let inbox = ApprovalInbox(root: dataRoot)
        let record: ApprovalRecord
        do {
            record = try await inbox.get(proposalID)
        } catch {
            return .object([
                "status": .string("refused"),
                "reason": .string(
                    StudioCanonError.unknownProposal(proposalID).errorDescription ?? "\(error)"
                ),
            ])
        }
        guard record.action == StudioCanonProposal.approvalAction else {
            return .object([
                "status": .string("refused"),
                "reason": .string(
                    "studio.canon_resolve: '\(proposalID)' is not a canon proposal."
                ),
            ])
        }
        _ = try StudioCanonProposal.draft(of: record)
        let resolved: ApprovalRecord
        if record.status == "pending" {
            resolved = try await inbox.resolve(
                proposalID, decision: decision, decidedBy: StudioCanonSeat.agent
            )
        } else {
            resolved = record
        }
        do {
            let outcome = try await StudioCanonProposal.applyResolved(
                record: resolved,
                dataRoot: dataRoot,
                provenance: provenance,
                standing: standing,
                note: nonblankDoorText(input.note)
            )
            switch outcome {
            case .applied(let title, let action, let written):
                if !written {
                    guard let persisted = try await studioStore().readCanon().first(where: { $0.proposalID == proposalID }) else {
                        throw StudioCanonError.unknownProposal(proposalID)
                    }
                    standing = persisted.standing
                }
                return try CanonResolved(work: title, action: action.rawValue, standing: standing.rawValue, rowWritten: written).answer(status: "ok")
            case .declined(let title):
                return try CanonResolved(work: title, action: "declined", rowWritten: false,
                    detail: "Nothing was written. The entries and the graph are untouched.").answer(status: "ok")
            }
        } catch let error as StudioCanonError {
            return .object([
                "status": .string("refused"),
                "reason": .string(error.errorDescription ?? "\(error)"),
            ])
        }
    }
}
