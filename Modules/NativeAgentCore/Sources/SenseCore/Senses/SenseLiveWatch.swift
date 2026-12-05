import NativeAgentCore
// Blueprint: | `SenseLiveWatch.swift` | Live watch identity and report port |

/// Live subscription evidence must follow the actual owner lifetime rather than the sense's declared mode.
public struct SenseLiveWatch: Sendable, Hashable {
    public let address: String
    public let senseID: String
    public let version: Int
    public let corner: SenseCorner

    public init(address: String, senseID: String, version: Int, corner: SenseCorner) {
        self.address = ContextSecretContentPolicy.redactedFragment(address)
        self.senseID = senseID; self.version = version; self.corner = corner
    }
}

public protocol SenseWatchReporting: Sendable {
    func liveWatches() async -> [SenseLiveWatch]
}
