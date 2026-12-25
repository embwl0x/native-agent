import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PresentationFaces.swift` | Root-scoped authored copy from frozen inputs; each copy key posts its finished snapshot to the face feed |

@MainActor
public final class PresentationFaces {
    private let faces: PartFaces
    public nonisolated init(tools: ToolsFacade, feed: FaceFeedSource) {
        faces = PartFaces(dataRoot: tools.dataRoot, feed: feed, key: { PageFaceKey.copy($0) }) { id, input, version in
            await tools.face(id: id, input: input, version: version)
        }
    }

    public func prepareSnapshot(_ key: String, input: JSONValue) async -> PartFaceSnapshot {
        await faces.sourceChanged(id: "presentation-copy", page: key, epoch: 0, input: input)
    }
}
