import SenseCore
// Blueprint: | `ExistingCornerReadOperation.swift` | Held corner-read context |

public struct ExistingCornerReadOperation: Sendable {
    public var sense: SenseReadOperation
    public var metadataOnly: Bool
    public var lookSource: String
    public var readingRaw: Bool
    public var passiveObservation: Bool
    public init(sense: SenseReadOperation, metadataOnly: Bool = false, lookSource: String = "direct", readingRaw: Bool = true,
        passiveObservation: Bool = false) {
        self.sense = sense
        self.metadataOnly = metadataOnly; self.lookSource = lookSource
        self.readingRaw = readingRaw; self.passiveObservation = passiveObservation
    }
}
