import Foundation
import SenseCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `GrowthWeekFace.swift` | Read weekly Growth evidence for its page |

actor GrowthWeekFace {
    private let faces: Task<PartFaces, Never>
    private var previous: JSONValue?
    private var epoch: UInt64 = 0

    init(dataRoot: URL, engine: @escaping @Sendable () throws -> NativeAgentEngine) {
        faces = Task { @MainActor in
            PartFaces(dataRoot: dataRoot) { id, input, version in
                do { return try await engine().tools.face(id: id, input: input, version: version) }
                catch { return .failure(.init(code: "door_unavailable", message: error.localizedDescription)) }
            }
        }
    }

    func read(_ input: JSONValue) async -> PartFaceSnapshot {
        if input != previous { epoch &+= 1; previous = input }
        let selectedEpoch = epoch
        return await faces.value.sourceChanged(id: "growth-week", epoch: selectedEpoch, input: input)
    }
}
