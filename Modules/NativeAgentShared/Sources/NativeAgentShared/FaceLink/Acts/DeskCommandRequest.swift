// Blueprint: | `DeskCommandRequest.swift` | Desk command and work item identity |

public struct DeskCommandRequest: Codable, Sendable, Equatable {
    public var command: String
    public var handle: String?
    public var arguments: [String: PartFace.Value]
    public init(command: String, handle: String?, arguments: [String: PartFace.Value]) {
        self.command = command
        self.handle = handle
        self.arguments = arguments
    }
}
