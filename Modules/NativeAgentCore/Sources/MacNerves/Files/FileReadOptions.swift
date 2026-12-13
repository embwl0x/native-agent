import NativeAgentCore
// Blueprint: | `FileReadOptions.swift` | Connector file-read mode, limits and admitted image output |

package let connectorReadFileDefaultMaxBytes = 200_000
let connectorListDirMaxEntries = 200
let connectorResultMaxChars = 30_000
public struct FileReadOptions: Sendable {
    public var metadataOnly: Bool
    public var watchMetadata: Bool
    public var imageSink: LocalToolImage.Sink?
    public init(metadataOnly: Bool = false, watchMetadata: Bool = false, imageSink: LocalToolImage.Sink? = nil) {
        self.metadataOnly = metadataOnly; self.watchMetadata = watchMetadata; self.imageSink = imageSink
    }
}
