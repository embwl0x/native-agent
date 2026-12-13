// Blueprint: | `ProtectedWindow.swift` | Native window identity and bounds |

public struct ProtectedWindow: Codable, Sendable, Equatable {
    public var number: Int
    public var frame: FaceRect
    public var keyHeld: Bool
    public init(number: Int, frame: FaceRect, keyHeld: Bool) {
        self.number = number
        self.frame = frame
        self.keyHeld = keyHeld
    }
}
