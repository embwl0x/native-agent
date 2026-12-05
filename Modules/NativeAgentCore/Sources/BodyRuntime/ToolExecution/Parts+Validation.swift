import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
import MacNerves
// Blueprint: | `Parts+Validation.swift` | Rehearsal and proof outcomes |

extension Parts {
    public func validate(_ named: String, input: JSONValue?, capture: Bool, faceSampleInput: JSONValue?,
                         facePages: [PartFaces], invocation: Invocation) async -> Outcome {
        var attempted = false
        do {
            guard let row = try row(named), let id = Self.string(row, "id") else { return try unknown(named) }
            let name = Self.string(row, "name") ?? id
            guard let candidate = try latest(row), row["candidateDigest"] != nil || row["status"] != .string("active") else {
                if row["status"] == .string("active") {
                    let detail = "\(id)'s saved version is already active: a save without trial:true goes live, so nothing waits to rehearse. "
                        + "See what it would do with authored.\(id) and preview:true; save with trial:true to rehearse a revision before it goes live."
                    return (false, detail, ["id": .string(id), "reason": .string("already_active"), "effects": .string("none"),
                        "remedy": .object(["kind": .string("inspect"),
                            "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("authored." + id),
                                "args": input ?? .object([:]), "preview": .bool(true)])]),
                            "instruction": .string("Preview the active version, or save a revision with trial:true to rehearse it first.")])])
                }
                return (false, "\(id) has no waiting version to rehearse; save a revision with ability.save.", ["id": .string(id),
                    "reason": .string("no_waiting_version"), "effects": .string("none"),
                    "remedy": .object(["kind": .string("inspect"),
                        "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("ability.read"),
                            "args": .object(["id": .string(id)])])]),
                        "instruction": .string("Read the ability, then save a revision with ability.save to rehearse it.")])])
            }
            var fields: [String: JSONValue] = ["id": .string(id), "name": .string(name), "candidate_digest": .string(candidate.digest),
                "effects": .string("none"), "effect": .string("none"), "read_only": .bool(true)]
            let calls = try await OwnedProgramRunner(dataRoot: root).analyze(candidate.program).calls
            _ = try await checkedCallShapes(calls, id: id, actions: candidate.program.dependencies, selfSchema: candidate.program.schema,
                invocation: invocation)
            if !calls.warnings.isEmpty { fields["warnings"] = .array(calls.warnings.map(JSONValue.string)) }
            do {
                attempted = true
                let (proof, faceChecked) = try await rehearse(candidate, capture: capture, input: input, faceSampleInput: faceSampleInput,
                    facePages: facePages, invocation: invocation)
                let replayed = Self.fields(proof)["tape"] != nil
                try mutate(id, turn: invocation.execution.turn) { current in
                    guard var row = current, (row["candidateDigest"] ?? row["codeFingerprint"]) == .string(candidate.digest) else {
                        throw Self.revisionInspection("state_changed", "A newer version replaced this rehearsal; read the current candidate.", id: id)
                    }
                    row["candidateValidation"] = .string(replayed ? "replayed" : "rehearsed")
                    return row
                }
                fields["validation_evidence"] = AbilityStore.validationEvidence(proof, fixtures: candidate.fixtures)
                fields["capture"] = Self.fields(proof)["capture"] ?? .null
                fields["next_call"] = .object(["action": .string("ability.read"), "args": .object(["id": .string(id)])])
                fields["execution"] = .string("rehearsed")
                if faceChecked { fields["rehearsal"] = .string("rehearsed-with-face") }
                let faceDetail = faceChecked ? " The sample face passed decoding, block kind, key, action and published page control checks." : ""
                if replayed {
                    let effectDetail = faceChecked ? "no effect ran" : "nothing ran"
                    return (true, """
                        Its recorded examples replayed exactly from the tape and \(effectDetail). That proves those examples, no other input or branch; \
                        ability.enable keeps it, and its live runs earn its record.
                        """ + faceDetail, fields)
                }
                return (true,
                    "The supplied inputs passed rehearsal; intercepted replies are not behavioral proof. Read its exact version before keeping it."
                        + faceDetail, fields)
            } catch let failure as SenseFailure where failure.code == "bad_input" {
                return (false, "Rehearsal needs input: \(failure.message)",
                        fields.merging(["reason": .string("bad_input"), "effects": .string("none"), "input_schema": candidate.program.schema,
                                        "execution": .string("attempted"), "remedy": failure.remedy ?? .null]) { $1 })
            }
        } catch {
            var fields = Self.fields(ToolHost.failure(error, effects: "none", execution: attempted ? "attempted" : "not_run"))
            fields["effects"] = .string("none")
            fields["effect"] = .string("none"); fields["read_only"] = .bool(true)
            fields["remedy"] = fields["remedy"] ?? Repair.remedy(owner: "ability " + named, nextCall: Self.readCall(named), tap: nil,
                instruction: "Read the waiting version and repair the reported rehearsal failure before validating it again.")
            return (false, "Rehearsal for \(named) did not complete: \(error.localizedDescription)", fields)
        }
    }
}
