// Blueprint: | `ProtectedWindow.swift` | Native window identity and bounds |

public struct ProtectedWindow: Codable, Sendable, Equatable {
    public var number: Int
    public var frame: FaceRect
    public var keyHeld: Bool
    public var name: String?
    public var holdsEntry: Bool
    public init(number: Int, frame: FaceRect, keyHeld: Bool, name: String?, holdsEntry: Bool) {
        self.number = number
        self.frame = frame
        self.keyHeld = keyHeld
        self.name = name
        self.holdsEntry = holdsEntry
    }
}
