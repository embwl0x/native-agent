import Foundation
// Blueprint: | `ArtifactGrant.swift` | Granted artifact bytes or resource reference |

public struct ArtifactGrant: Codable, Sendable, Equatable {
    public var resource: ResourceGrant?
    public var bytes: Data?
    public var mimeType: String
    public var name: String
    public var warnings: [String]
    public init(resource: ResourceGrant?, bytes: Data?, mimeType: String, name: String, warnings: [String]) {
        self.resource = resource
        self.bytes = bytes
        self.mimeType = mimeType
        self.name = name
        self.warnings = warnings
    }
}
