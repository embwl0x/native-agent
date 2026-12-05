import SenseCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `Parts+Rehearsal.swift` | Intercepted rehearsal and declared face input |

extension Parts {
    /// Intercept every host call during rehearsal so sealing cannot claim unobserved effects.
    func rehearse(_ candidate: OwnedProgramStore.Candidate, capture: Bool, input: JSONValue?, faceSampleInput: JSONValue?,
                  facePages: [PartFaces], invocation: Invocation) async throws -> (proof: JSONValue, faceChecked: Bool) {
        guard let base = invocation.host else {
            throw PartError.invalid("Rehearsal needs the gated app door of a conversation or wake run.")
        }
        try await checkDependencies(candidate, invocation: invocation)
        let key = try await SwiftNativeManifestSigner(dataRoot: root).loadOrCreateSigningKey()
        let broker = ToolPrimitiveBroker(permissions: try PartReachGrant.parse(candidate.program.permissions), abilityID: candidate.id, dataRoot: root,
            readPaths: JSONValue.stringArray(Self.fields(Self.fields(candidate.manifest)["reach"] ?? .null)["readPaths"] ?? .array([])))
        let dataRoot = root
        let openScreenWatch = invocation.openScreenWatch
        let faceHost = ToolHost(base: base, candidate: candidate, broker: broker, dataRoot: root, openScreenWatch: nil,
            projection: true, admission: {})
        let face = Self.fields(Self.fields(candidate.manifest)["face"] ?? .null)["projection"] == .bool(true)
        let schema = face ? Self.faceNeeds(candidate.program.schema) : candidate.program.schema
        var ownerPages: [PartFaceSnapshot] = []
        if face {
            for pages in facePages {
                let snapshots = await pages.snapshots
                ownerPages += snapshots.sorted { $0.key < $1.key }.map(\.value).filter {
                    $0.part == candidate.id && ($0.levers != nil || $0.keyLevers != nil)
                }
            }
        }
        let selfAction = candidate.program.entry.callable ? "authored." + candidate.id : nil
        let turn = invocation.execution.turn
        do {
            let result = try await store.validate(candidate, key: key, capture: capture, input: input, faceSampleInput: faceSampleInput,
                runner: OwnedProgramRunner(dataRoot: root).rehearsal(),
                host: { input in
                    ToolHost(base: base, candidate: candidate, broker: broker, dataRoot: dataRoot, openScreenWatch: openScreenWatch,
                        readOnly: ToolHost.readOnly(candidate, input: input), admission: {})
                }, faceHost: faceHost, ownerPages: ownerPages,
                execution: invocation.execution,
                prepareFace: { try await self.prepareFace(id: candidate.id, input: $0) },
                actionExists: { action in
                    if action == selfAction { return true }
                    return try base.action(action) != nil
                }, documentReadAllowed: { try AppActionBinding.action(input: $0.input, turn: turn)?.read == true }) { input, label in
                if let problem = input.schemaProblem(schema: schema) {
                    throw SenseFailure(code: "bad_input", message: "\(label): \(problem.words).", remedy: .object([
                        "kind": .string("correct_arguments"), "instruction": .string(
                            "Correct the input to match \(problem.expected) in ability.validate for \(candidate.id)."), "next_call": .null]))
                }
            }
            await broker.close()
            return result
        } catch {
            await broker.close()
            throw error
        }
    }

    /// A face reads the facts it needs from its owner's packet, and packets grow: a face part's input is checked only for what the part
    /// declares it needs. A field beyond its declaration is never refused, and a declared field it does not require may be null.
    static func faceNeeds(_ schema: JSONValue) -> JSONValue {
        guard case .object(var rules) = schema else { return schema }
        if rules["additionalProperties"] == .bool(false) { rules.removeValue(forKey: "additionalProperties") }
        let required = Set((rules["required"]?.arrayValue ?? []).compactMap(\.stringValue))
        if case .object(let properties)? = rules["properties"] {
            rules["properties"] = .object(Dictionary(uniqueKeysWithValues: properties.map { name, property in
                (name, required.contains(name) ? faceNeeds(property) : ToolSchema.nullable(faceNeeds(property)))
            }))
        }
        if let items = rules["items"] { rules["items"] = faceNeeds(items) }
        return .object(rules)
    }
}
