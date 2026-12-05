// Blueprint: | `BotArtifact.swift` | Helper run artifact references and metadata. |

public struct BotArtifact: Codable, Equatable, Sendable {
    public let name: String
    public let path: String
    public var type: String? = nil
    public var mime: String? = nil
    public var base64: String? = nil
    public var byteSize: Int? = nil
    public init(name: String, path: String) { self.name = name; self.path = path }
}
