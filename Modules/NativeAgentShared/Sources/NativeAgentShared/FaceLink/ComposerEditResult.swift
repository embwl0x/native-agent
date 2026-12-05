// Blueprint: | `ComposerEditResult.swift` | Composer edit disposition and readback |

public struct ComposerEditResult: Codable, Sendable, Equatable {
    public var disposition: ComposerEditDisposition
    public var snapshot: ComposerSnapshot
    public init(disposition: ComposerEditDisposition, snapshot: ComposerSnapshot) {
        self.disposition = disposition
        self.snapshot = snapshot
    }
}
