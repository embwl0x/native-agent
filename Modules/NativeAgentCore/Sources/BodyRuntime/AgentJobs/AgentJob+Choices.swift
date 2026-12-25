import PersistenceCore
// Blueprint: | `AgentJob+Choices.swift` | What can be done with a commission now, each act named with its consequence and the exact attempt it means, derived once for the agent's reading, the return and the Desk |

extension AgentJob {
    struct Act: Sendable, Equatable {
        enum Kind: String, Sendable {
            case stop, withdraw, interrupt, accept, release, look = "look_again", check = "check_again"
        }

        let kind: Kind
        let label: String
        let means: String
        let action: String
        let args: [String: JSONValue]

        var field: String { kind.rawValue + "_with" }
        var judges: Bool { kind == .accept || kind == .release }
        var call: ActionCall { ActionCall(action: action, args: args) }
        var words: String { "{" + args.sorted { $0.key < $1.key }.map { "\($0.key):\"\($0.value.stringValue ?? "")\"" }.joined(separator: ", ") + "}" }
    }

    func naming(_ args: [String: JSONValue]) -> [String: JSONValue] {
        var named = args
        named["attempt"] = attempt.map { .string($0.id) }
        return named
    }

    var acts: [Act] { state.isTerminal ? endedActs : openActs }

    private var openActs: [Act] {
        let target: [String: JSONValue] = ["agent": .string(agent), "job": .string(id)]
        func stop(_ label: String, _ means: String) -> Act {
            Act(kind: .stop, label: label, means: means, action: "agent.cancel", args: naming(target))
        }
        if isChecking {
            return [stop("Stop the check", "The check is stopped. The answer it was checking stays, marked as one whose check did not finish.")]
        }
        guard let send else {
            if attempt?.stop != nil {
                return [stop("Stop following", "It was already asked to stop and has not confirmed. NativeAgent stops following it; it may go on over there.")]
            }
            return [stop(isOwn ? "Stop the line" : "Stop it", "It is asked to stop where it is. What it already gave stays with the job.")]
        }
        switch send {
        case .claude:
            return [stop("Stop watching", "NativeAgent stops waiting for the answer. The message and that Claude session are left alone, so the work there goes on.")]
        case .codex(let thread):
            let watching = stop("Stop watching", "NativeAgent stops waiting for the answer. The message and that Codex thread are left alone, so the work there goes on.")
            let there: [String: JSONValue] = ["agent": .string(agent), "thread": .string(thread)]
            if let codexTurn {
                return [Act(kind: .interrupt, label: "Ask Codex to interrupt",
                            means: "Codex is asked to interrupt this exact turn. NativeAgent keeps watching until the interruption is confirmed.",
                            action: "codex.stop", args: there.merging(["turn": .string(codexTurn)]) { _, new in new }), watching]
            }
            guard codexWait == .queued, let attempt else { return [watching] }
            return [Act(kind: .withdraw, label: "Take the message back",
                        means: "Codex gives the queued message back if it has not started it, and nothing runs.",
                        action: "codex.stop", args: there.merging(["client_id": .string(attempt.id)]) { _, new in new }), watching]
        }
    }

    var canLookAgain: Bool {
        endingUnknown && restored != true && (judgment == nil || stoppedByHer == true)
            && (send != nil || !isOwn && (session != nil || attempt?.called != nil))
    }

    var canCheckAgain: Bool {
        guard done?.command != nil, state.isTerminal, ending == .finished, restored != true, judgment == nil, worktree?.discarded != true else { return false }
        switch check?.verdict {
        case .unfinished?, .cutOff?, .unavailable?: return true
        case .passed?, .failed?, .unchanged?, nil: return false
        }
    }

    private var endedActs: [Act] {
        let target = naming(["agent": .string(agent), "job": .string(id)])
        var again: [Act] = []
        if canLookAgain {
            again.append(Act(kind: .look, label: "Look again", means: "The same session is read once more and nothing is sent. "
                + "If that turn's ending can now be told for certain, it replaces this one.", action: "agent.read", args: target))
        }
        if canCheckAgain {
            again.append(Act(kind: .check, label: "Run the check again", means: "The same check runs once more on what it left. The work itself is not done again.",
                action: "agent.check", args: target))
        }
        guard judgment == nil else { return again }
        let args = naming(["ending": .string(returnOnce)])
        return again + [
            Act(kind: .accept, label: "Accept it", means: "This ending is taken as good. Accept it only after verifying it.", action: "agent.accept", args: args),
            Act(kind: .release, label: "Let it go", means: "This ending is closed without being accepted. What it gave stays in the record.",
                action: "agent.release", args: args),
        ]
    }
}
