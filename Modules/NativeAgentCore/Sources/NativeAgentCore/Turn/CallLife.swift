import Foundation
// Blueprint: | `CallLife.swift` | Describe call liveness and assess URLSession task state |

public struct CallLife: Sendable {
    public enum Answer: Sendable { case alive, dead(String), unknown, waitingOnPerson(String) }
    public let what: String
    public let alive: @Sendable () async -> Answer
    public init(what: String, alive: @escaping @Sendable () async -> Answer) { self.what = what; self.alive = alive }
}

extension CallLife {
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
