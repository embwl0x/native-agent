import NativeAgentCore
import SenseCore
import Synchronization
// Blueprint: | `ReplyChoices.swift` | Reply paths selected across a turn and its nested calls |

public final class ReplyChoices: Sendable {
    private let chosen = Mutex<[TurnCheckpoint.ReplyChoice]>([])
    public init() {}
    public func choose(_ path: String, fromTurnImage: Bool = false) {
        chosen.withLock { choices in
            if let index = choices.firstIndex(where: { $0.path == path }) {
                if fromTurnImage { choices[index].fromTurnImage = true }
            } else { choices.append(.init(path: path, fromTurnImage: fromTurnImage)) }
        }
    }

    public func paths(for turn: Turn) -> [String] {
        selections(for: turn).map(\.path)
    }

    package func selections(for turn: Turn) -> [TurnCheckpoint.ReplyChoice] {
        let restricted = turn.untrustedSteering
        return chosen.withLock { $0.filter { !restricted || $0.fromTurnImage } }
    }
}
