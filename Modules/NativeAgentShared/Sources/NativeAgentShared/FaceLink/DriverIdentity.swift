// Blueprint: | `DriverIdentity.swift` | Identity for pointer or keyboard control |

public struct DriverIdentity: Codable, Sendable, Equatable {
    public var session: String
    public var turn: String
    public init(session: String, turn: String) {
        self.session = session
        self.turn = turn
    }
}
