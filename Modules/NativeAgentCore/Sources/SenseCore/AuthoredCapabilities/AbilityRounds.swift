import Synchronization
import NativeAgentCore
// Blueprint: | `AbilityRounds.swift` | Turn-local tracking of in-flight and completed ability rounds |

/// Executions report their accounting identity here, independent of the door verb that reached them.
public final class AbilityRounds: Sendable {
    public struct Version: Hashable, Sendable {
        public let id: String
        public let key: String
    }
    private struct State: Sendable {
        var pending: Set<Version> = []
        var rounds: [Version: Int] = [:]
    }
    private let state = Mutex(State())
    public init() {}
    func ran(id: String, version: String) {
        state.withLock { $0.pending.insert(Version(id: id, key: version)) }
    }
    public func endRound() throws {
        try state.withLock { state in
            var next = state.rounds
            for version in state.pending {
                let (count, overflow) = (next[version] ?? 0).addingReportingOverflow(1)
                guard !overflow else { throw ToolFailureError("Round accounting overflow for \(version.id)@\(version.key).", effects: .none,
                    owner: "ability round accounting", code: "accounting_overflow", instruction: "Inspect this turn's round accounting.", recovery: .inspect) }
                next[version] = count
            }
            state.rounds = next; state.pending = []
        }
    }
    /// Settlement claims these observations once, whether the turn replied or stopped.
    public func take() throws -> [Version: Int] {
        try endRound()
        return state.withLock { state in
            let rounds = state.rounds
            state.rounds = [:]
            return rounds
        }
    }
}
