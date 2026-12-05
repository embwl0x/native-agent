// Blueprint: | `MacControlFace.swift` | Mac control choices and reading state |

public struct MacControlFace: FaceValue {
    public var driverAllowed: Bool?
    public var handoffWouldChange: Bool?
    public var handoffGeneration: UInt64?
    public var driver: DriverIdentity?
    public var state: FaceReadState
    public init(driverAllowed: Bool?, handoffWouldChange: Bool?, handoffGeneration: UInt64?, driver: DriverIdentity?, state: FaceReadState) {
        self.driverAllowed = driverAllowed
        self.handoffWouldChange = handoffWouldChange
        self.handoffGeneration = handoffGeneration
        self.driver = driver
        self.state = state
    }
}
