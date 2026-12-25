import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TrashReturn.swift` | A move admitted for one removal still has to find that entry in the Trash and read it back in its place |

package struct TrashReturn: TurnPart, Sendable {
    package static let unset: TrashReturn? = nil
    package var receipt: String { step.id }
    let step: UndoStep
    let destination: String

    package init(_ step: UndoStep, destination: String) {
        self.step = step
        self.destination = destination
    }

    func move(from source: URL, to target: URL, root: URL) throws
        -> (source: PhysiologySelfWriteRegistry.FileGeneration, target: PhysiologySelfWriteRegistry.FileGeneration?) {
        guard let identity = step.identity, source.path.utf8.elementsEqual(step.after.utf8),
              target.path.utf8.elementsEqual(destination.utf8) else { throw VerifiedPath.Failure.notFound }
        func transfer() throws -> (source: PhysiologySelfWriteRegistry.FileGeneration, target: PhysiologySelfWriteRegistry.FileGeneration?) {
            let moved = try VerifiedPath.transfer(from: source, to: target, copy: false, overwrite: false, restoring: identity)
            guard try VerifiedPath.identity(at: target) == identity else {
                throw ToolFailureError("I couldn't confirm the item after moving it.", effects: .unknown)
            }
            return moved
        }
        if step.action == "make.remove" {
            return try MakeStudio(dataRoot: root).putBack(step, from: source, to: target, move: transfer)
        }
        return try transfer()
    }
}
