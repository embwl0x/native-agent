// Blueprint: | `LoopRestartOutcome.swift` | Reported outcome of a maintenance loop restart |

public enum LoopRestartOutcome: Sendable, Equatable {
    case restarted(loopId: String)
    case requiresRelaunch(loopId: String)
    case unknown(loopId: String)
    case unavailable(loopId: String, reason: String)

    public var didRestart: Bool {
        if case .restarted = self { return true }
        return false
    }

    public var loopId: String {
        switch self {
        case .restarted(let id), .requiresRelaunch(let id), .unknown(let id), .unavailable(let id, _):
            return id
        }
    }

    public var surfaceMessage: String? {
        switch self {
        case .restarted:
            return nil
        case .requiresRelaunch(let id):
            return "The \(id) loop keeps its launch-time settings until you relaunch NativeAgent."
        case .unknown(let id):
            return "No running \(id) loop to reconfigure — relaunch NativeAgent to pick up the change."
        case .unavailable(let id, let reason):
            return "The \(id) loop could not restart. \(reason)"
        }
    }
}
