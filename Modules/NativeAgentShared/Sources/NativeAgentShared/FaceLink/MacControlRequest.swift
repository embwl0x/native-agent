// Blueprint: | `MacControlRequest.swift` | Named Mac control and supplied arguments |

public struct MacControlRequest: Codable, Sendable, Equatable {
    public var action: String
    public var arguments: [String: PartFace.Value]
    public var checking: Bool?
    public init(action: String, arguments: [String: PartFace.Value], checking: Bool? = nil) {
        self.action = action
        self.arguments = arguments
        self.checking = checking
    }
}
