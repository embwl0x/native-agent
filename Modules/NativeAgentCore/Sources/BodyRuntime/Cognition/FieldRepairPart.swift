import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `FieldRepairPart.swift` | Hold a field repair's call and settle its result |

actor FieldRepairPart {
    enum Key: NativeAgentCore.TurnPart { static let unset: FieldRepairPart? = nil }
    static let id = "native-field-repair"
    let input: JSONValue
    let reading: OrganismDreamRepair.Reading
    private(set) var plan: OrganismDreamRepair.Plan?

    init(_ reading: OrganismDreamRepair.Reading) {
        self.reading = reading
        input = reading.input
    }

    func read(root: URL, parent: Turn?) async throws -> OrganismDreamRepair.Plan {
        let engine = NativeAgentEngine.forRoot(root)
        let envelope = parent?.envelope ?? TurnEnvelope.native("background:field-repair", surface: "field-repair")
        var turn = parent ?? Turn(dataRoot: root, session: "field-repair")
        if turn[AppActionBinding.Parts.self] == nil { turn[AppActionBinding.Parts.self] = engine.partBinding }
        turn[Key.self] = self
        let input = self.input
        let result = try await engine.withPartDoor(envelope: envelope, fileAccess: turn.fileAccess ?? "auto", turn: turn) { door in
            await Parts(root: root).call(id: Self.id, input: input,
                within: .init(actions: [], capabilities: []), invocation: door.invocation, as: JSONValue.self)
        }
        switch result {
        case .success:
            guard let plan else {
                throw PartCallError(code: "bad_field_repair", message: "The organism received no verified field repair plan.")
            }
            return plan
        case .failure(let error) where error.code == "cancelled": throw CancellationError()
        case .failure(let error): throw error
        }
    }

    func keep(_ plan: OrganismDreamRepair.Plan) { self.plan = plan }
}
