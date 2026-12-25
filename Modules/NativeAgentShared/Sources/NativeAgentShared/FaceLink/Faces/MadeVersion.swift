// Blueprint: | `MadeVersion.swift` | The piece and version chosen for a reply, independent of whether its dimensions could be read |

public struct MadeVersion: Codable, Sendable, Hashable {
    public let ref: String
    public let version: Int

    public init(ref: String, version: Int) {
        self.ref = ref
        self.version = version
    }
}
