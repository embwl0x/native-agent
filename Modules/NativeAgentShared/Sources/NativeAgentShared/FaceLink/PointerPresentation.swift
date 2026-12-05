// Blueprint: | `PointerPresentation.swift` | Pointer position and current presentation |

public struct PointerPresentation: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var pressed: Bool
    public var name: String?
    public var driver: DriverIdentity?
    public init(x: Double, y: Double, pressed: Bool, name: String?, driver: DriverIdentity?) {
        self.x = x
        self.y = y
        self.pressed = pressed
        self.name = name
        self.driver = driver
    }
}
