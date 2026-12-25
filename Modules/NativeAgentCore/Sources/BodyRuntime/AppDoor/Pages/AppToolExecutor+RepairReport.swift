import CryptoKit
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+RepairReport.swift` | A helper or scheduled run tells the agent what blocks it |

extension AppToolExecutor {
    func runRepairReport(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let owner: String
        let helper = turn.standingBot ?? turn.botContract?.definition
        if let helper, turn.session == helper.sessionID {
            owner = helper.sessionID
        } else if case let .wake(part, .schedule, _) = turn.abilityRunSource {
            owner = "abilities/" + part
        } else if turn.session == PartWakeCoordinator.session || WorkConversation.handle(turn.session) != nil,
                  turn.envelope?.agent == "self", turn.envelope?.declaredRemote == false,
                  let work = turn.envelope?.workIdentity, work.hasPrefix("carry.") {
            owner = work
        } else {
            return Self.doorRefusal("no_run_to_report", "A helper or scheduled run can use this action to report its own blocker.",
                remedy: "inspect", "Read Home for what is wrong now.", next: ["page": .string("home")])
        }
        guard let problem = input["problem"]?.nonblankString else {
            return Self.doorRefusal("invalid_args", "Describe what blocked this run and what would unblock it.",
                remedy: "correct_arguments", "Pass problem as text.")
        }
        try Task.checkCancellation()
        let words = NativeAppSecretRedactor.redactText(problem)
        let fingerprint = SHA256Hex.encode(SHA256.hash(data: Data(words.utf8)).prefix(16))
        do {
            try await Attention.postChecked(Happening(.body, subject: "run-blocked:" + owner, door: "stem", who: "self",
                words: owner + " says it cannot go on: " + words, once: "run-blocked:" + turn.id + ":" + fingerprint,
                peers: turn.peerSteering?.checkpointSources, elevated: turn.peerSteering?.elevatedSources), dataRoot: turn.dataRoot)
        } catch {
            throw ToolFailureError("Could not confirm the report was delivered: \(error.localizedDescription)",
                effects: .unknown, owner: "experiences/experiences.sqlite", recovery: .repair)
        }
        return try DetailAnswer(detail: "Told to the agent; it comes back in Thoughts.").answer(status: "ok", ["effects": .string("occurred")])
    }
}
