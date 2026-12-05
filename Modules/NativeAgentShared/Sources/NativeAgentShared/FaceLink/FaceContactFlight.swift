// Blueprint: | `FaceContactFlight.swift` | Pending contact message and delivery state |

public struct FaceContactFlight: Codable, Sendable, Equatable {
    public var record: String
    public var session: String
    public var isRunning: Bool
    public var liveLine: String?
    public init(record: String, session: String, isRunning: Bool, liveLine: String?) {
        self.record = record
        self.session = session
        self.isRunning = isRunning
        self.liveLine = liveLine
    }
}
