import Foundation
// Blueprint: | `AgentRoundTripProof.swift` | Round-trip route identity, versions and credential evidence. |

public struct AgentRoundTripProof: Codable, Sendable, Equatable {
    public let at: String
    public let endpoint: URL
    public let executable: String?
    public let version: String?
    public let workspace: String
    public let credentialKey: String?
    public var appVersion: String?
    /// Retain recipe digest as well as version to detect hand edits that do not bump versions.
    public var recipeVersion: Int?
    public var recipeDigest: String?
}
