import SenseCore
import CryptoKit
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `Parts+BundledSeed.swift` | Parts bundled seed admission from the shipped current part contract; whether a kept version is that part |

extension Parts {
    func activeSeedFingerprint(_ id: String) throws -> String? {
        guard let selected = try abilities.selectedPartSnapshot(id), selected.row["status"] == .string("active"),
              let file = selected.file, AbilityStore.isSeed(file) else { return nil }
        let digest = try selected.decodeCandidate(using: store).candidate.digest
        guard selected.row["codeFingerprint"] == .string(digest) else {
            throw Self.revisionFailure("state_changed", "The selected part differs from its sealed version.", id: id)
        }
        return digest
    }

    package func seedCandidate(_ seed: AbilityStore.File, invocation: Invocation) async throws -> OwnedProgramStore.Candidate {
        let record = seed.record.filter { !["kind", "version"].contains($0.key) }
        guard case .string(let description)? = record["description"], !description.isEmpty else {
            throw PartError.invalid("Seed \(seed.id) needs a description in its record. Fix the bundled seed and relaunch.")
        }
        let actions = try Self.declaredStrings(record["actions"], name: "actions")
        let permissions = try Self.declaredStrings(Self.fields(seed.part["reach"] ?? .null)["capabilities"], name: "reach.capabilities")
        let schema = AbilityStore.answeredInputSchema(seed.part["answers"]) ?? record["inputSchema"] ?? .object(["type": .string("object")])
        let manifest = record.merging([
            "id": .string(seed.id), "name": record["name"] ?? .string(seed.id), "origin": .object(["by": .string("hers")]),
            "language": .string("javascript"), "inputSchema": schema, "actions": .array(actions.map(JSONValue.string)),
        ]) { _, value in value }.merging(seed.part) { _, value in value }
        let analysis = try await OwnedProgramRunner(dataRoot: root).analyze(seed.body)
        return try OwnedProgramStore.Candidate(
            program: OwnedProgram(kind: .part, id: seed.id, version: "seed", source: seed.body,
                entry: analysis.partEntry(header: seed.part),
                schema: schema, dependencies: actions, permissions: permissions, resident: seed.part["resident"] == .bool(true), analysis: analysis),
            manifest: .object(manifest), fixtures: .array([]), dependencyShapes: try dependencyShapes(actions, invocation: invocation), prior: .null)
    }

    func followsShipped(_ candidate: OwnedProgramStore.Candidate, invocation: Invocation) async throws -> Bool {
        guard let url = try AbilityStore.seedURL(candidate.id) else { return false }
        let seed = try AbilityStore.decode(url)
        guard seed.kind == .part, seed.id == candidate.id, OwnedProgramStore.sameCode(seed.body, candidate.program.source) else { return false }
        return try await OwnedProgramStore.samePart(candidate, seedCandidate(seed, invocation: invocation))
    }

    package func bundledSeed(_ seed: AbilityStore.File, candidate: OwnedProgramStore.Candidate, invocation: Invocation) async throws
        -> AbilityStore.File? {
        let manifest = Self.fields(candidate.manifest)
        let version: Int64 = if case .int(let value)? = seed.metadata["version"] { value } else { 1 }
        guard try !store.isCurrentSeed(candidate, version: version) else { return nil }
        try await checkDependencies(candidate, invocation: invocation)
        let signer = ManifestSigner(dataRoot: root)
        let key = try await signer.loadOrCreateSigningKey()
        var file = try store.bundledSeed(candidate, version: version, key: key)
        guard let proof = file.metadata["proof"] else { throw PartError.invalid("Bundled seed \(seed.id) has no admission proof.") }
        let admission = try await signer.sign(["id": .string(seed.id), "candidate": .string(candidate.digest), "proof": proof, "by": .string("user")])
        let stamp = Self.now()
        file.metadata["record"] = .object(manifest.merging([
            "status": .string("active"), "createdAt": .string(stamp), "updatedAt": .string(stamp),
            "codeFingerprint": .string(candidate.digest), "activePath": .string(try abilities.path(id: seed.id).path),
            "admission": .object(admission),
        ]) { _, value in value })
        return file
    }

}
