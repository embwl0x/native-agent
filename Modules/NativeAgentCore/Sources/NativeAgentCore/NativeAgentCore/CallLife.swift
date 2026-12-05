import Foundation
// Blueprint: | `CallLife.swift` | Describe call liveness and assess URLSession task state |

/// What a call waits on, as its owner sees it: a child process, a request, an app under automation. The owner attaches it to the call's watch
/// (`TurnDeadline.watching`) for as long as the wait lasts, reports each sign of life with `moved()`, and answers "is it alive?" when the
/// call has been quiet. The answer, never the time that passed, decides whether the call ends.
public struct CallLife: Sendable {
    /// `waitingOnPerson` keeps the call waiting and shows the turn its words: the wait is the user's, not silence to judge.
    public enum Answer: Sendable { case alive, dead(String), unknown, waitingOnPerson(String) }
    public let what: String
    public let alive: @Sendable () async -> Answer
    public init(what: String, alive: @escaping @Sendable () async -> Answer) { self.what = what; self.alive = alive }
}

extension CallLife {
    /// What a call waits on when it waits on a request: alive while its task runs, however quiet, as a running process is; dead once the task
    /// has completed or is being cancelled. Bytes, as they move, are the call's life, reported by whoever receives them.
    public static func request(_ task: URLSessionTask, what: String) -> CallLife {
        CallLife(what: what) {
            switch task.state {
            case .running: .alive
            case .canceling, .completed: .dead("\(what) has ended without an answer")
            case .suspended: .unknown
            @unknown default: .unknown
            }
        }
    }
}
