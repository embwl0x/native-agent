import Foundation
import PersistenceCore
import DeskCore
import SenseCore
import NativeAgentShared
// Blueprint: | `WorkspaceFaces.swift` | Publish and invalidate workspace faces under their held host |

@MainActor final class WorkspaceFaces {
    private let faces: PartFaces

    private init(dataRoot: URL, invocation: Parts.Invocation) {
        faces = PartFaces(dataRoot: dataRoot) { id, input, version in
            await Parts(root: dataRoot).face(id: id, input: input, version: version, invocation: invocation)
        }
    }

    static func read(_ input: JSONValue, dataRoot: URL, invocation: Parts.Invocation) async -> PartCallResult<PartFace> {
        let root = dataRoot.standardizedFileURL
        let owner = WorkspaceFaces(dataRoot: root, invocation: invocation)
        let snapshot = await owner.faces.sourceChanged(id: "workspace-readout", epoch: 0, input: input)
        if snapshot.status == .ready, let face = snapshot.face { return .success(face) }
        return .failure(snapshot.error ?? .init(code: snapshot.status.rawValue, message: "Workspace face " + snapshot.status.rawValue))
    }
}
