// Blueprint: | `TrustPresetRequest.swift` | Requested Trust preset and confirmation |

public struct TrustPresetRequest: Codable, Sendable, Equatable {
    public var preset: String
    public var confirmed: Bool
    public var expectedRevision: String
    public init(preset: String, confirmed: Bool, expectedRevision: String) {
        self.preset = preset
        self.confirmed = confirmed
        self.expectedRevision = expectedRevision
    }
}
