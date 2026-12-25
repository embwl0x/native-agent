import Foundation
import MacNerves
import NativeAgentShared
import SenseCore
// Blueprint: | `NativeAgentEngine+Decided.swift` | What the approval's own record says after an act that answers it, from the Mac or the phone, first answer and Check alike: the decision is recorded as the user asked, or another one stands and is told in the record's words, or it still waits once the act is no longer running, or neither when the record could not be read; the work it allows is told in the record's words and never decides whether the answer was taken |

extension NativeAgentEngine {
    func decided(_ outcome: FaceActOutcome, by call: PartFace.Call?, operation: UUID?) async -> FaceActOutcome {
        guard let id = call?.decides, let answer = call?.answers else { return outcome }
        let record: ApprovalRecord
        do { record = try await ApprovalInbox(root: dataRoot).get(id) }
        catch { return outcome }
        var told = outcome
        guard record.state == .resolved else {
            guard await !pages.acting(operation) else { return outcome }
            if outcome.unresolved {
                told = FaceActOutcome(failure: WireFailure(code: "decision_not_recorded",
                    message: "Your answer was not recorded. This still waits for you.", cause: outcome.failure?.message, effects: .none),
                    effects: .none, accepted: true)
            }
            told.decision = .waiting
            return told
        }
        guard record.settled(as: answer) else {
            told = FaceActOutcome(words: record.decisionWords, effects: .none, accepted: true, revision: outcome.revision)
            told.decision = .otherwise
            return told
        }
        told.decision = .recorded
        guard outcome.unresolved else { return told }
        told.failure?.effects = .known
        told.effects = .known
        told.accepted = true
        told.words = record.decisionWords
        return told
    }
}
