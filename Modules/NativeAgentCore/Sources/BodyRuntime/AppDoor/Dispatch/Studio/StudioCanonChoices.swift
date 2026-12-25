import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `StudioCanonChoices.swift` | The same open decisions in studio.canon, the agent's hour and the journal entries for each work |

struct StudioCanonChoices: Sendable {
    static let decision = "I can leave it open or use studio.canon_resolve {proposal_id, decision:approve|deny}."

    private enum Choice: Sendable {
        case pending(String, StudioCanonProposalDraft)
        case unavailable(String, String)
    }

    private var choices: [Choice] = []
    private(set) var failure: String?

    static func read(dataRoot: URL) async -> Self {
        var reading = Self()
        do {
            let pending = try await ApprovalInbox(root: dataRoot).list(filter: ApprovalFilter(
                status: "pending", action: StudioCanonProposal.approvalAction
            ))
            reading.choices = pending.map { record in
                do { return .pending(record.id, try StudioCanonProposal.draft(of: record)) }
                catch { return .unavailable(record.id, error.localizedDescription) }
            }
        } catch {
            reading.failure = "Pending canon proposals could not be read: \(error.localizedDescription)"
        }
        return reading
    }

    var proposals: [CanonProposalEntry] {
        choices.map { choice in
            switch choice {
            case .unavailable(let id, let reason):
                CanonProposalEntry(id: id, unavailable: reason)
            case .pending(let id, let draft):
                CanonProposalEntry(id: id, action: draft.action.rawValue, title: draft.workTitle,
                    creator: draft.workCreator, evidenceKind: draft.evidenceKind.rawValue,
                    evidenceEntryIds: draft.evidenceEntryIDs, recurrenceCount: draft.recurrenceCount, recallHits: draft.recallHits,
                    lastActivityAt: draft.lastActivityAt, elapsedSilenceWindows: draft.evidenceKind == .silence ? draft.elapsedSilenceWindows : nil)
            }
        }
    }

    static func journal(turn: Turn, surface: String) async -> Self {
        guard turn.doorPreview == nil, turn.personAct == nil, !turn.untrustedSteering,
              StudioContext.surfaces.contains(ContextSurface(rawValue: surface)),
              case .success = StudioCanonSeatGate.liveTurnProvenance(turn: turn, dispatchSurface: surface) else { return Self() }
        return await read(dataRoot: turn.dataRoot)
    }

    func entry(_ entry: StudioJournalEntry) -> JournalEntry {
        JournalEntry(entry, canonChoice: line(for: entry.work))
    }

    var hourLine: String? {
        if failure != nil { return "I couldn't read my pending choices in studio.canon." }
        return line(for: nil)
    }

    private func line(for work: StudioWork?) -> String? {
        guard !choices.isEmpty else { return nil }
        let key = work.map { StudioCanonLaw.workKey(title: $0.title, creator: $0.creator) }
        var lines: [String] = []
        for choice in choices {
            guard case .pending(let id, let draft) = choice else {
                if key == nil { lines.append("Unreadable proposal in studio.canon") }
                continue
            }
            var name = ""
            if let key {
                guard StudioCanonLaw.workKey(title: draft.workTitle, creator: draft.workCreator) == key else { continue }
            } else {
                let label = NativeContextProjectionText.clean(draft.workTitle + (draft.workCreator.map { " — " + $0 } ?? ""))
                guard !ContextSecretContentPolicy.containsSecretLikeContent(label) else {
                    lines.append("Work withheld in studio.canon")
                    continue
                }
                name = " " + (label.count > 48 ? String(label.prefix(47)) + "…" : label)
            }
            let evidence = switch draft.evidenceKind {
            case .silence: "silent since " + String(draft.lastActivityAt.prefix(10))
            case .recurrence, .pulledInProduction: "retrievals \(draft.recallHits), recurrences \(draft.recurrenceCount)"
            }
            let row = "\(id) \(draft.action.rawValue)\(name)? \(evidence)"
            guard !NativeContextProjectionText.containsDisallowedControl(row),
                  !ContextSecretContentPolicy.containsSecretLikeContent(row) else {
                lines.append("Proposal withheld in studio.canon")
                continue
            }
            lines.append(row)
        }
        guard !lines.isEmpty else { return nil }
        let body = lines.joined(separator: "\n")
        if key != nil { return body + ". " + Self.decision }
        return "My studio.canon choices. " + Self.decision + "\n" + EvidenceFrame.quoted(body)
    }
}
