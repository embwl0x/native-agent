import Foundation
import Observation
// Blueprint: | `FacePageSession+Decisions.swift` | An approval answered once, held by its id wherever this process draws it (the Inbox, a chat card, Today, a sheet): `Call.decides` names the approval a call answers; from the press every row offering that answer says "Recording your decision…" and takes no second one, and only the approval's own record settles it (`FaceActOutcome.decision`): recorded, never offered again, whatever became of the work; decided otherwise (another device, another scope), closed with the record's own words for what was decided and where; still waiting, offered again; not known, held with Check on every row that offers it. A row whose reading no longer offers the answer says what the act still waits for |

extension PartFace.Call {
    public var decides: String? {
        guard answers != nil, case .string(let id)? = args["id"] else { return nil }
        return id
    }

    public var answers: InboxActionVocabulary.ApprovalAction? {
        switch action {
        case "inbox.approve": .approve
        case "inbox.deny": .reject
        case "inbox.act": args["action"]?.stringValue.flatMap(InboxActionVocabulary.ApprovalAction.init(rawValue:))
        default: nil
        }
    }
}

extension PartFace.Row {
    var decides: String? { actions?.lazy.compactMap { $0.call?.decides }.first }
}

@MainActor @Observable final class FaceDecisions {
    enum Standing {
        case sent, recorded
        case otherwise(String)
        case unsure(FaceActSubmission, FaceActOutcome)
    }

    static let shared = FaceDecisions()
    private var standing: [String: Standing] = [:]

    subscript(_ row: PartFace.Row) -> Standing? { row.decides.flatMap { standing[$0] } }
    subscript(_ call: PartFace.Call?) -> Standing? { call?.decides.flatMap { standing[$0] } }

    func send(_ call: PartFace.Call) {
        if let id = call.decides { standing[id] = .sent }
    }

    func settle(_ submission: FaceActSubmission, _ outcome: FaceActOutcome) {
        guard let id = submission.expectedCall.decides else { return }
        standing[id] = switch outcome.decision {
        case .recorded?: .recorded
        case .otherwise?: .otherwise(outcome.words ?? "This was already decided.")
        case .waiting?: nil
        case nil: outcome.unresolved ? .unsure(submission, outcome) : outcome.failure == nil ? .recorded : nil
        }
    }
}

extension FacePageSession {
    public func deciding(_ item: FaceItemID, _ row: PartFace.Row) -> String? {
        let operation = self.operation(for: item.stateKey)
        switch FaceDecisions.shared[row] {
        case .sent?: return "Recording your decision\u{2026}"
        case .recorded?: return "Your decision is recorded."
        case .otherwise(let words)?: return words
        case .unsure?: return operation?.outcome?.unresolved == true ? nil : "Not sure your decision was recorded."
        case nil:
            guard row.decides == nil, let operation, operation.outcome == nil,
                  operation.submission.expectedCall.decides != nil, operation.submission.expectedCall.action != "inbox.deny" else { return nil }
            return "Waiting for its result\u{2026}"
        }
    }

    public func isDecided(_ row: PartFace.Row) -> Bool {
        switch FaceDecisions.shared[row] {
        case .recorded?, .otherwise?: true
        case .sent?, .unsure?, nil: false
        }
    }

    public func unsureElsewhere(_ item: FaceItemID, _ row: PartFace.Row) -> Bool {
        guard case .unsure? = FaceDecisions.shared[row], !held(item) else { return false }
        return true
    }

    public func checkDecision(_ item: FaceItemID, _ row: PartFace.Row, door: any FaceDoor) {
        guard case .unsure(let submission, let outcome)? = FaceDecisions.shared[row], !held(item) else { return }
        let state = editRow(item.stateKey)
        withMutation(keyPath: \.operations) { state.operation = Operation(submission: submission, item: item, outcome: outcome) }
        check(item, door: door)
    }
}
