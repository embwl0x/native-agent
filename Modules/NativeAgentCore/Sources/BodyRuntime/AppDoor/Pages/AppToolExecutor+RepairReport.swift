import CryptoKit
import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+RepairReport.swift` | Accept a helper or scheduled run's blocker through RepairOwed |

extension AppToolExecutor {
    func runRepairReport(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let owner: String
        let helper = turn.standingBot ?? turn.botContract?.definition
        if let helper, turn.session == helper.sessionID {
            owner = helper.sessionID
        } else if case let .wake(part, .schedule, _) = turn.abilityRunSource {
            owner = "abilities/" + part
        } else if turn.session == PartWakeCoordinator.session || turn.session == Attention.stream,
                  turn.envelope?.agent == "self", turn.envelope?.declaredRemote == false,
                  let work = turn.envelope?.workIdentity, work.hasPrefix("carry.") {
            owner = work
        } else {
            return Self.doorRefusal("no_run_to_report", "A helper or scheduled run can use this action to report its own blocker.",
                remedy: "inspect", "Read Home's OWED line to see repairs already recorded.", next: ["page": .string("home")])
        }
        guard let problem = input["problem"]?.nonblankString else {
            return Self.doorRefusal("invalid_args", "Describe what blocked this run and what would unblock it.",
                remedy: "correct_arguments", "Pass problem as text.")
        }
        try Task.checkCancellation()
        let words = NativeAppSecretRedactor.redactText(problem)
        let fingerprint = SHA256.hash(data: Data(words.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let operation = "run.blocked:" + owner + ":" + fingerprint
        do {
            try await RepairOwed.oweChecked(turn.dataRoot, id: "run-blocked:" + turn.id, kind: .run, steeredBy: turn.steeringStamp(),
                evidence: [.init(source: "turn", id: turn.id)], operation: operation, owner: owner, words: words)
        } catch {
            throw ToolFailureError("Could not confirm the repair report was recorded: \(error.localizedDescription)",
                effects: .unknown, owner: "experiences/experiences.sqlite", recovery: .repair)
        }
        return .object(["status": .string("ok"), "effects": .string("occurred"), "operation": .string(operation),
            "detail": .string("Recorded on Home's OWED line.")])
    }
}
