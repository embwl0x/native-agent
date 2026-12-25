import Synchronization
import NativeAgentCore
// Blueprint: | `AbilityRounds.swift` | One count per tool round for each version and each input it ran this turn |

public final class AbilityRounds: Sendable {
    public struct Version: Hashable, Sendable {
        public let id: String
        public let key: String
    }
    public struct Count: Sendable {
        var total = 0
        var inputs: [String: Int] = [:]
    }
    private struct State: Sendable {
        var pending: [Version: Set<String>] = [:]
        var rounds: [Version: Count] = [:]
    }
    private let state = Mutex(State())
    public init() {}
    func ran(id: String, version: String, input: String?) {
        state.withLock { state in
            state.pending[Version(id: id, key: version), default: []].formUnion(input.map { [$0] } ?? [])
        }
    }
    public func endRound() throws {
        try state.withLock { state in
            var next = state.rounds
            for (version, inputs) in state.pending {
                var measured = next[version] ?? Count()
                let (count, overflow) = measured.total.addingReportingOverflow(1)
                guard !overflow else { throw ToolFailureError("Round accounting overflow for \(version.id)@\(version.key).", effects: .none,
                    owner: "ability round accounting", code: "accounting_overflow", instruction: "Inspect this turn's round accounting.", recovery: .inspect) }
                measured.total = count
                for digest in inputs { measured.inputs[digest, default: 0] += 1 }
                next[version] = measured
            }
            state.rounds = next; state.pending = [:]
        }
    }
    public func take() throws -> [Version: Count] {
        try endRound()
        return state.withLock { state in
            let rounds = state.rounds
            state.rounds = [:]
            return rounds
        }
    }
}
