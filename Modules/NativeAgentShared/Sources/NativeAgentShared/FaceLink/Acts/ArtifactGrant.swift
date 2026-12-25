import Foundation
// Blueprint: | `ArtifactGrant.swift` | Granted artifact bytes, resource reference or local attachment receipt |

public struct ArtifactGrant: Codable, Sendable, Equatable {
    public var resource: ResourceGrant?
    public var bytes: Data?
    public var mimeType: String
    public var name: String
    public var local: FaceAttachment?
    public var warnings: [String]
    public init(resource: ResourceGrant?, bytes: Data?, mimeType: String, name: String, warnings: [String]) {
        self.resource = resource
        self.bytes = bytes
        self.mimeType = mimeType
        self.name = name
        self.warnings = warnings
    }
}
