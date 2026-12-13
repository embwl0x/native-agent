// Blueprint: | `MacControlFace.swift` | Mac control allowance, handoff evidence and read state |

public struct MacControlFace: FaceValue {
    public var driverAllowed: Bool?
    public var handoffWouldChange: Bool?
    public var handoffGeneration: UInt64?
    public var state: FaceReadState
    public init(driverAllowed: Bool?, handoffWouldChange: Bool?, handoffGeneration: UInt64?, state: FaceReadState) {
        self.driverAllowed = driverAllowed
        self.handoffWouldChange = handoffWouldChange
        self.handoffGeneration = handoffGeneration
        self.state = state
    }
}
