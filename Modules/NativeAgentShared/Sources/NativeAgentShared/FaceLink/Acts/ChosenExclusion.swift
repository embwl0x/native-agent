// Blueprint: | `ChosenExclusion.swift` | Application exclusion bundle ID and deletion confirmation returned by the chooser |

public struct ChosenExclusion: Codable, Sendable, Equatable {
    public var bundleID: String
    public var confirmed: Bool
    public init(bundleID: String, confirmed: Bool) {
        self.bundleID = bundleID
        self.confirmed = confirmed
    }
}
