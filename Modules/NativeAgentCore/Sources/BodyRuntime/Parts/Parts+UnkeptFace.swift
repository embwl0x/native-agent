import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Parts+UnkeptFace.swift` | A face no part holds yet (a conversation's pane): its source drawn, from input its caller prepared and masked once, as a candidate on the rehearsal's projection host, every primitive, action and notebook call refused |

extension Parts {
    @concurrent func face(source: String, id: String, input prepared: NativeAgentSecretRedactor.FaceInput,
                          invocation: Invocation) async -> PartCallResult<JSONValue> {
        do {
            guard let base = invocation.host else { throw PartError.invalid("A face is drawn through an app door; this call has none.") }
            let candidate = try OwnedProgramStore.Candidate(
                program: OwnedProgram(kind: .part, id: id, version: SHA256Hex.of(utf8: source), source: source, entry: .face),
                manifest: .object(["face": .object(["projection": .bool(true)])]), fixtures: .array([]),
                dependencyShapes: .object([:]), prior: .null)
            let broker = ToolPrimitiveBroker(permissions: [], abilityID: id, dataRoot: root, readPaths: [])
            let host = ToolHost(base: base, candidate: candidate, broker: broker, dataRoot: root, openScreenWatch: nil,
                projection: true, admission: {})
            var execution = invocation.execution
            execution.wake = nil
            let receipt = await OwnedProgramRunner(dataRoot: root).run(candidate.owned, input: prepared.value, preview: false, replay: nil,
                host: host, execution: execution)
            await broker.close()
            return Self.callResult(receipt, as: JSONValue.self)
        } catch {
            return .failure((error as? PartCallError) ?? .init(
                code: error is CancellationError ? "cancelled" : (error as? SenseFailure)?.code ?? "bad_face", message: error.localizedDescription))
        }
    }
}
