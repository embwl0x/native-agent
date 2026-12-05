// Blueprint: | `FaceReadState.swift` | Waiting, ready and unavailable feed states |

public enum FaceReadState: Codable, Sendable, Equatable {
    case waiting(on: String)
    case ready
    case unavailable(WireFailure)
}
