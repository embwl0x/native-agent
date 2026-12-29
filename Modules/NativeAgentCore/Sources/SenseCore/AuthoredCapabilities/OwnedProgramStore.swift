import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OwnedProgramStore.swift` | Sealed program candidates, selection proofs and rehearsal lifecycle |

public struct OwnedProgramStore: Sendable {
    public static let hostRevision = "owned-program-1"
    public let root: URL

    public init(root: URL) {
        let folder = root.standardizedFileURL.resolvingSymlinksInPath()
        self.root = folder.lastPathComponent == "abilities" ? folder : folder.deletingLastPathComponent().appendingPathComponent("abilities")
    }

    private var abilities: AbilityStore { AbilityStore(dataRoot: root.deletingLastPathComponent()) }

    public static func conversionSources(_ value: JSONValue?) throws -> JSONValue {
        guard case .array(let sources) = value ?? .array([]), sources.allSatisfy({
            guard case .string(let digest) = $0 else { return false }
            return digest.count == 64 && digest.allSatisfy { $0.isHexDigit && !$0.isUppercase }
        }) else { throw SenseFailure(code: "bad_input", message: "converts lists original source SHA-256 digests from the conversion census.") }
        return .array(sources)
    }

    public struct Candidate: Sendable, Equatable {
        public let id: String
        public let program: OwnedProgram
        public let manifest: JSONValue
        public let fixtures: JSONValue
        public let dependencyShapes: JSONValue
        public let prior: JSONValue
        public var digest: String { program.version }
        public var owned: OwnedProgram { program }

        public init(program: OwnedProgram, manifest: JSONValue, fixtures: JSONValue,
                    dependencyShapes: JSONValue, prior: JSONValue) throws {
            self.id = program.id
            self.manifest = manifest; self.fixtures = fixtures
            self.dependencyShapes = dependencyShapes; self.prior = prior
            let identity = try OwnedProgramStore.digest(program: program, manifest: manifest,
                fixtures: fixtures, dependencyShapes: dependencyShapes, prior: prior)
            self.program = OwnedProgram(kind: program.kind, id: program.id, version: identity,
                source: program.source, entry: program.entry, schema: program.schema,
                dependencies: program.dependencies, permissions: program.permissions,
                reach: program.reach, seconds: program.seconds, resident: program.isResident, analysis: program.analysis)
        }
    }

    public func stage(_ candidate: Candidate, turn: Turn?, writing: () -> Void = {}) throws {
        try CapabilityLifecycle.requireWrite(turn: turn)
        try check(candidate)
        try AbilityStore.withLock {
            if try retained(id: candidate.id, matching: { $0 == candidate }) != nil { return }
            guard let kind = candidate.program.storeKind else {
                throw SenseFailure(code: "bad_input", message: "This program is not an ability.")
            }
            let id = candidate.id
            let versions = try [AbilityStore.Slot.current, .previous].compactMap { slot -> Int64? in
                guard let file = try abilities.read(id: id, slot: slot), case .int(let version)? = file.metadata["version"] else { return nil }
                return version
            }
            guard (versions.max() ?? 0) < Int64.max else { throw SenseFailure(code: "bad_input", message: "Ability version overflow.") }
            try abilities.write(file(candidate, kind: kind, version: (versions.max() ?? 0) + 1), slot: .next, turn: turn, writing: writing)
        }
    }

    private func file(_ candidate: Candidate, kind: AbilityStore.Kind, version: Int64) throws -> AbilityStore.File {
        let id = candidate.id
        if kind != .sense, try BuiltInSenses.defaults().contains(where: { $0.record.id.caseInsensitiveCompare(id) == .orderedSame }) {
            throw SenseFailure(code: "bad_input", message: "Ability id collision: \(id) is a bundled sense.")
        }
        guard var descriptor = try value(candidate).objectValue, var program = descriptor["program"]?.objectValue else {
            throw SenseFailure(code: "integrity", message: "Candidate descriptor has no program object.")
        }
        program.removeValue(forKey: "source")
        descriptor["program"] = .object(program)
        return try AbilityStore.File(id: candidate.id, kind: kind,
            metadata: ["candidate": .object(descriptor), "version": .int(version)], body: candidate.program.source, pathExtension: "js")
    }

    package func isCurrentSeed(_ candidate: Candidate, version: Int64) throws -> Bool {
        guard let kind = candidate.program.storeKind else {
            throw SenseFailure(code: "bad_input", message: "This program is not an ability.")
        }
        return try abilities.isCurrentSeed(file(candidate, kind: kind, version: version))
    }

    package static func turnCandidate(_ seed: AbilityStore.File, analysis: OwnedProgram.Analysis) throws -> Candidate {
        guard seed.kind == .turn else {
            throw SenseFailure(code: "bad_input", message: "Bundled program \(seed.id) needs its kind's seed candidate.")
        }
        guard analysis.functions["step"] != nil else { throw SenseFailure(code: "bad_input", message: "A turn program needs step(state, event).") }
        return try Candidate(program: OwnedProgram(kind: .turn, id: seed.id, version: "seed", source: seed.body,
            entry: .run, resident: true, analysis: analysis), manifest: .object(seed.record), fixtures: .array([]), dependencyShapes: .object([:]), prior: .null)
    }

    package func bundledSeed(_ candidate: Candidate, version: Int64, key: SymmetricKey) throws -> AbilityStore.File {
        try check(candidate)
        guard let kind = candidate.program.storeKind else {
            throw SenseFailure(code: "bad_input", message: "This program is not an ability.")
        }
        var file = try file(candidate, kind: kind, version: version)
        file.metadata["proof"] = try sealedProof(candidate, evidence: ["domain": .string("owned-program-seed")], key: key)
        return file
    }

    package func sealTurn(_ file: inout AbilityStore.File, analysis: OwnedProgram.Analysis, key: SymmetricKey) throws {
        let candidate = try Self.turnCandidate(file, analysis: analysis)
        guard case .int(let version)? = file.metadata["version"] else { throw CocoaError(.fileReadCorruptFile) }
        let stored = try self.file(candidate, kind: .turn, version: version)
        file.metadata["candidate"] = stored.metadata["candidate"]
        file.metadata["proof"] = try sealedProof(candidate, evidence: ["domain": .string("owned-program-kept")], key: key)
    }

    public func load(id: String, digest: String) throws -> Candidate {
        guard let retained = try retained(id: id, matching: { $0.digest == digest }) else {
            throw SenseFailure(code: "integrity", message: "The ability version is no longer retained.")
        }
        return retained.candidate
    }

    package func retainedPart(id: String, digest: String, in snapshot: AbilityStore.CatalogSnapshot) throws
        -> (slot: AbilityStore.Slot, file: AbilityStore.File, candidate: Candidate)? {
        let match = try retained(id: id, in: snapshot.source, including: { $0.kind == .part && $0.pathExtension == "js" },
            matching: { $0.digest == digest })
        if let match, !match.candidate.program.isPart {
            throw SenseFailure(code: "integrity", message: "The retained part contains a different kind of program.")
        }
        return match
    }

    package struct Selection: Sendable {
        package let candidate: Candidate
        package let path: URL
        fileprivate let proof: JSONValue?
    }

    package func selection(_ file: AbilityStore.File) throws -> Selection {
        Selection(candidate: try decode(file), path: try abilities.path(id: file.id, pathExtension: file.pathExtension), proof: file.metadata["proof"])
    }

    func selection(_ file: AbilityStore.File, in snapshot: AbilityStore.FileSnapshot) throws -> Selection {
        Selection(candidate: try decode(file, in: snapshot), path: try abilities.path(id: file.id, pathExtension: file.pathExtension),
                  proof: file.metadata["proof"])
    }

    private func decode(_ file: AbilityStore.File, in snapshot: AbilityStore.FileSnapshot) throws -> Candidate {
        let key = "\(file.id)\u{0}\(file.pathExtension)\u{0}\(file.bodyDigest)"
        let cached = try snapshot.candidates.read(key) { (file: file, candidate: try decode(file)) }
        if cached.file == file { return cached.candidate }
        return try decode(file)
    }

    private func decode(_ file: AbilityStore.File) throws -> Candidate {
        guard var fields = file.metadata["candidate"]?.objectValue,
              var programFields = fields["program"]?.objectValue else {
            throw SenseFailure(code: "integrity", message: "The candidate descriptor is incomplete.")
        }
        programFields["source"] = .string(file.body); fields["program"] = .object(programFields)
        guard
              let programValue = fields["program"], case .object(let descriptor) = programValue,
              let schema = descriptor["schema"], let manifest = fields["manifest"], let fixtures = fields["fixtures"],
              let dependencies = fields["dependencyShapes"], let prior = fields["prior"] else {
            throw SenseFailure(code: "integrity", message: "The candidate descriptor is incomplete.")
        }
        let decoded = try JSONDecoder().decode(OwnedProgram.self, from: programValue.serializedData(pretty: false))
        try decoded.validate()
        let program = OwnedProgram(kind: decoded.kind, id: decoded.id, version: decoded.version,
            source: decoded.source, entry: decoded.entry, schema: schema, dependencies: decoded.dependencies,
            permissions: decoded.permissions, reach: decoded.reach, seconds: decoded.seconds, resident: decoded.isResident, analysis: decoded.analysis)
        guard file.part == (try AbilityStore.File.header(["candidate": .object(fields)])) else {
            throw SenseFailure(code: "integrity", message: "Part header differs from its exact candidate. Propose it again.")
        }
        let candidate = try Candidate(program: program, manifest: manifest, fixtures: fixtures,
                                      dependencyShapes: dependencies, prior: prior)
        guard candidate.id == file.id else {
            throw SenseFailure(code: "integrity", message: """
                The ability file does not own its sealed program. Preserve the file and propose it under its actual identity.
                """)
        }
        guard decoded.version == candidate.digest else {
            throw SenseFailure(code: "integrity", message: "Candidate source, manifest or fixtures changed. Propose it again.")
        }
        return candidate
    }

    public func conversions(id: String) throws -> [Candidate] {
        guard Self.component(id) else { throw SenseFailure(code: "bad_input", message: "Invalid owned program identity.") }
        return try [AbilityStore.Slot.current, .previous, .next]
            .compactMap { try abilities.read(id: id, slot: $0) }
            .filter { $0.metadata["candidate"] != nil }.map(decode)
            .filter { $0.manifest.objectValue?["converts"]?.arrayValue?.isEmpty == false }
            .sorted { $0.digest < $1.digest }
    }

    public func bind(_ candidate: Candidate, receipts: [JSONValue], key: SymmetricKey,
                     captured: JSONValue? = nil, turn: Turn?) throws -> JSONValue {
        try CapabilityLifecycle.requireWrite(turn: turn)
        guard try load(id: candidate.id, digest: candidate.digest) == candidate else {
            throw SenseFailure(code: "integrity", message: "Candidate changed during validation.")
        }
        var evidence: [String: JSONValue] = ["domain": .string("owned-program-validation"), "receipts": .array(receipts),
            "capture": .string("Rehearsed supplied fixtures. Intercepted replies are not behavioral evidence; no other input or branch is proven.")]
        if let captured {
            evidence["capturedFixtures"] = captured
            evidence["capture"] = .string(OwnedProgramFixtures.summary(captured))
        }
        if let tape = Self.tape(candidate.fixtures) {
            let calls = tape.reduce(0) { $0 + ($1.objectValue?["calls"]?.arrayValue?.count ?? 0) }
            evidence["tape"] = .object(["examples": .int(Int64(tape.count)), "calls": .int(Int64(calls)),
                                        "consumed": .string("complete"), "effects": .string("none")])
            evidence["capture"] = .string("""
                Replayed \(tape.count) recorded examples (\(calls) calls): every call intercepted, matched exactly and answered from the tape, all of it \
                consumed, no effect run. It proves those examples; no other input or branch is proven.
                """)
        }
        return try seal(candidate, evidence: evidence, key: key, turn: turn)
    }

    public static func tape(_ fixtures: JSONValue) -> [JSONValue]? {
        guard let cases = fixtures.arrayValue, !cases.isEmpty,
              cases.allSatisfy({ $0.objectValue?["tape"] == .bool(true) }) else { return nil }
        return cases
    }

    package static func awaitsRehearsal(_ candidate: Candidate, proof: JSONValue?) -> Bool {
        candidate.fixtures.arrayValue?.isEmpty == false && proof?.objectValue?["receipts"]?.arrayValue?.isEmpty != false
    }

    public func kept(_ candidate: Candidate, key: SymmetricKey, turn: Turn?) throws {
        try CapabilityLifecycle.requireWrite(turn: turn)
        try AbilityStore.withLock {
            if try existingProof(candidate, key: key) != nil { return }
            _ = try seal(candidate, evidence: ["domain": .string("owned-program-kept")], key: key, turn: turn)
        }
    }

    public func follow(_ candidate: Candidate, key: SymmetricKey, turn: Turn?) throws {
        try CapabilityLifecycle.requireWrite(turn: turn)
        try AbilityStore.withLock {
            if try existingProof(candidate, key: key)?.objectValue?["whole"] == .bool(true) { return }
            _ = try seal(candidate, evidence: ["domain": .string("owned-program-seed"), "whole": .bool(true)], key: key, turn: turn)
        }
    }

    public static func samePart(_ a: Candidate, _ b: Candidate) throws -> Bool {
        func header(_ candidate: Candidate) throws -> [String: JSONValue] {
            var fields = (candidate.manifest.objectValue ?? [:]).filter { AbilityStore.partKeys.contains($0.key) }
            if case .object(var learned)? = fields["learned"] {
                learned.removeValue(forKey: "trial")
                fields["learned"] = learned.isEmpty ? nil : .object(learned)
            }
            return try AbilityStore.partHeader(fields)
        }
        let sameHeader = try header(a) == header(b)
        return sameHeader && a.fixtures == b.fixtures && sameWords(a.manifest.objectValue ?? [:], b.manifest.objectValue ?? [:]) && a.id == b.id && sameCode(a.program.source, b.program.source) && a.program.entry == b.program.entry
            && Set(a.program.dependencies) == Set(b.program.dependencies)
            && Set(a.program.permissions) == Set(b.program.permissions) && a.program.isResident == b.program.isResident
    }

    package static func sameWords(_ a: [String: JSONValue], _ b: [String: JSONValue]) -> Bool {
        func words(_ fields: [String: JSONValue]) -> [String: JSONValue] {
            var words = fields.filter { ["name", "description", "triggers", "params", "inputSchema"].contains($0.key) }
            if words["name"] == fields["id"] { words["name"] = nil }
            if var schema = words["inputSchema"]?.objectValue {
                if schema["properties"] == .object([:]) { schema["properties"] = nil }
                words["inputSchema"] = schema == ["type": .string("object")] ? nil : .object(schema)
            }
            return words.filter { $0.value != .null && $0.value != .array([]) && $0.value != .object([:]) }
        }
        return words(a) == words(b)
    }

    public static func sameCode(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func samePart(_ file: AbilityStore.File, as shipped: Candidate) throws -> Bool {
        guard Self.sameCode(file.body, shipped.program.source),
              let digest = file.metadata["candidate"]?.objectValue?["program"]?.objectValue?["version"]?.stringValue else { return false }
        return try Self.samePart(load(id: file.id, digest: digest), shipped)
    }

    private func seal(_ candidate: Candidate, evidence: [String: JSONValue], key: SymmetricKey, turn: Turn?) throws -> JSONValue {
        let proof = try sealedProof(candidate, evidence: evidence, key: key)
        try AbilityStore.withLock {
            guard let retained = try retained(id: candidate.id, matching: { $0 == candidate }) else {
                throw SenseFailure(code: "integrity", message: "The ability version is no longer retained.")
            }
            var file = retained.file
            file.metadata["proof"] = proof
            try abilities.write(file, slot: retained.slot, turn: turn)
        }
        return proof
    }

    private func sealedProof(_ candidate: Candidate, evidence: [String: JSONValue], key: SymmetricKey) throws -> JSONValue {
        var fields = evidence.merging([
            "candidate": .string(candidate.digest), "fixtures": .string(try Self.hash(candidate.fixtures)),
            "entry": .string(candidate.program.entry.rawValue), "hostRevision": .string(Self.hostRevision),
            "dependencies": candidate.dependencyShapes,
        ]) { _, value in value }
        fields["seal"] = .string(try Self.seal(.object(fields), key: key))
        return .object(fields)
    }

    @concurrent public func validate(_ candidate: Candidate, key: SymmetricKey, capture: Bool = false, input: JSONValue? = nil,
                         faceSampleInput: JSONValue?, runner: any OwnedProgramRunning, host: @Sendable (JSONValue) -> any OwnedProgramHostProfile,
                         faceHost: any OwnedProgramHostProfile, ownerPages: [PartFaceSnapshot], execution: OwnedProgramExecution,
                         prepareFace: @Sendable (JSONValue) async throws -> NativeAgentSecretRedactor.FaceInput,
                         actionExists: @Sendable (String) throws -> Bool,
                         documentReadAllowed: @Sendable (PartFace.Call) throws -> Bool,
                         checkInput: @Sendable (JSONValue, String) throws -> Void) async throws -> (proof: JSONValue, faceChecked: Bool) {
        let turn = execution.turn
        try CapabilityLifecycle.requireWrite(turn: turn)
        try Task.checkCancellation()
        let projectsFace = candidate.manifest.objectValue?["face"]?.objectValue?["projection"] == .bool(true)
        if faceSampleInput != nil, !projectsFace {
            throw SenseFailure(code: "bad_input", message: "faceSampleInput requires a version that declares face.projection.")
        }
        let prior = try savedValidation(candidate, key: key, capture: capture, input: input)
        let savedRehearsal = prior.rehearsal
        if let savedRehearsal, !projectsFace { return (savedRehearsal, false) }
        var captured = prior.captured
        let replaying = Self.tape(candidate.fixtures) != nil
        if !replaying, candidate.fixtures.arrayValue?.contains(where: { $0.objectValue?["tape"] != nil }) == true {
            throw SenseFailure(code: "bad_input", message: "Fixtures are all recorded tape or all hand-written; this candidate mixes them. Save it again.")
        }
        let program = candidate.owned
        let faceOnly = projectsFace && program.entry == .face
        let faceProgram = projectsFace ? OwnedProgram(kind: program.kind, id: program.id, version: program.version,
            source: program.source, entry: .face, dependencies: program.dependencies, permissions: program.permissions,
            seconds: program.seconds, analysis: program.analysis) : nil
        let recording = !replaying && captured == nil && (candidate.fixtures.arrayValue?.isEmpty == true || capture && !faceOnly)
        let fixtures = recording ? [.object(["input": input ?? .object([:])])] : (captured ?? candidate.fixtures).arrayValue ?? []
        if faceOnly, recording, faceSampleInput != nil, input == nil, !capture {
            throw SenseFailure(code: "bad_input", message: "The face sample checks drawing. Supply fixtures, input or capture:true to rehearse this version.")
        }
        guard !fixtures.isEmpty else {
            throw SenseFailure(code: "bad_input", message: "Supply fixtures or capture input for validation.")
        }
        let rehearsal = {
            var rehearsal = execution
            rehearsal.options.handsBack = true; rehearsal.wake = nil
            return rehearsal
        }()

        func rehearseFace(_ face: OwnedProgram, input: JSONValue, label: String) async throws -> [String: JSONValue] {
            try Task.checkCancellation()
            try checkInput(input, label)
            let prepared: NativeAgentSecretRedactor.FaceInput
            do { prepared = try await prepareFace(input) }
            catch is CancellationError { throw CancellationError() }
            catch { throw SenseFailure(code: "bad_face", message: "\(label): \(error.localizedDescription)") }
            let receipt = await runner.run(face, input: prepared.value, preview: false, replay: nil, host: faceHost, execution: rehearsal)
            var fields = receipt.objectValue ?? [:]
            _ = OwnedProgramRunner.journal(fields.removeValue(forKey: "journal_ref"))
            try Self.checkFace(fields, input: input, label: label, ownerPages: ownerPages,
                actionExists: actionExists, documentReadAllowed: documentReadAllowed)
            return fields
        }

        var receipts: [JSONValue] = []
        for (index, value) in fixtures.enumerated() where savedRehearsal == nil {
            try Task.checkCancellation()
            let fields = value.objectValue ?? [:]
            guard let input = fields["input"], recording || replaying || fields["expected"] != nil else {
                throw SenseFailure(code: "bad_input", message: "Fixture \(index + 1) requires input and expected returned JSON.")
            }
            if !faceOnly { try checkInput(input, "Fixture \(index + 1) input") }
            let interceptor = OwnedProgramFixtures(base: host(input), calls: recording ? nil : fields["calls"]?.arrayValue ?? [],
                                                   decisions: recording || captured != nil)
            let answers = fields["answers"]?.arrayValue ?? []
            var replay: OwnedProgramRunner.Replay?
            var final: [String: JSONValue] = [:]
            for pass in 0...answers.count {
                if faceOnly, let faceProgram {
                    final = try await rehearseFace(faceProgram, input: input, label: "Fixture \(index + 1) face(input)")
                    receipts.append(.object(final.merging(["input": input]) { _, input in input }))
                    break
                }
                let receipt = await runner.run(program, input: input, preview: false, replay: replay,
                    host: interceptor, execution: rehearsal)
                final = receipt.objectValue ?? [:]
                let held = OwnedProgramRunner.journal(final.removeValue(forKey: "journal_ref"))
                receipts.append(.object(final.merging(["input": input]) { _, input in input }))
                if final["status"] == .string("ok") { break }
                guard !recording, pass < answers.count, final["status"] == .string("stopped"),
                      ["decide", "irreversible", "users_step", "would_card"].contains(final["reason"]?.stringValue ?? ""),
                      let journal = held else {
                    let failure = (final["stopped"] ?? final["error"])?.objectValue ?? [:]
                    throw SenseFailure(code: "validation_failed", message: """
                        Example \(index + 1) stopped: \(failure["reason"]?.stringValue ?? "runtime") — \
                        \(failure["detail"]?.stringValue ?? failure["message"]?.stringValue ?? "Fix the candidate or supply exact fixtures.")
                        """)
                }
                replay = OwnedProgramRunner.Replay(journal: journal, answer: answers[pass], recheckReads: false)
            }
            guard final["status"] == .string("ok"), await interceptor.finished,
                  try (recording || replaying || JSONValue.fromEncodable(final["returned"] ?? .null)
                      == JSONValue.fromEncodable(fields["expected"] ?? .null)) else {
                guard !replaying else {
                    throw SenseFailure(code: "fixture_mismatch", message: """
                        Its calls differ from recorded example \(index + 1): a call the tape does not hold, in another order or with other arguments, or \
                        one it holds left unmade. No effect ran.
                        """)
                }
                let difference = try JSONValue.firstDifference(expected: .fromEncodable(fields["expected"] ?? .null),
                                                               returned: .fromEncodable(final["returned"] ?? .null))
                throw SenseFailure(code: "fixture_mismatch",
                    message: "Example \(index + 1) differs: \(difference ?? "a call it supplies was never made"). No effect ran.")
            }
            if recording {
                let fixture: JSONValue = .array([.object(["input": input, "calls": .array(await interceptor.recorded),
                                                         "expected": final["returned"] ?? .null])])
                guard try fixture.serializedData(pretty: false).count <= candidate.program.materialLimit else {
                    throw SenseFailure(code: "output_limit", message: """
                        The captured fixture exceeds the candidate's material limit. Supply smaller input or explicit fixtures.
                        """)
                }
                captured = fixture
            }
        }
        if let faceProgram {
            if let faceSampleInput {
                _ = try await rehearseFace(faceProgram, input: faceSampleInput, label: "faceSampleInput")
            } else if !faceOnly || savedRehearsal != nil {
                for (index, fixture) in fixtures.enumerated() {
                    guard let input = fixture.objectValue?["input"] else {
                        throw SenseFailure(code: "bad_input", message: "Fixture \(index + 1) requires input.")
                    }
                    _ = try await rehearseFace(faceProgram, input: input, label: "Fixture \(index + 1) face(input)")
                }
            }
        }
        let proof = try savedRehearsal ?? bind(candidate, receipts: receipts, key: key, captured: captured, turn: turn)
        return (proof, faceProgram != nil)
    }

    private func savedValidation(_ candidate: Candidate, key: SymmetricKey, capture: Bool, input: JSONValue?) throws
        -> (captured: JSONValue?, rehearsal: JSONValue?) {
        var captured: JSONValue?
        var savedRehearsal: JSONValue?
        guard let retained = try retained(id: candidate.id, matching: { $0 == candidate }) else {
            throw SenseFailure(code: "integrity", message: "The ability version is no longer retained.")
        }
        if retained.file.metadata["proof"] != nil {
            let saved = try proof(candidate, key: key)
            if let fixtures = saved.objectValue?["capturedFixtures"] {
                captured = fixtures
                if let input, captured?.arrayValue?.first?.objectValue?["input"] != input {
                    throw SenseFailure(code: "stale_validation", message: """
                        This candidate already has a sealed capture with another input. Save a new candidate to capture different input.
                        """)
                }
            }
            if (captured != nil || !capture && input == nil),
               (captured ?? candidate.fixtures).arrayValue?.isEmpty == false,
               saved.objectValue?["domain"] == .string("owned-program-validation"),
               saved.objectValue?["receipts"]?.arrayValue?.isEmpty == false {
                savedRehearsal = saved
            }
        }
        return (captured, savedRehearsal)
    }

    private static func checkFace(_ receipt: [String: JSONValue], input: JSONValue, label: String, ownerPages: [PartFaceSnapshot],
                                  actionExists: (String) throws -> Bool, documentReadAllowed: (PartFace.Call) throws -> Bool) throws {
        try Task.checkCancellation()
        guard receipt["status"] == .string("ok") else {
            let failure = (receipt["stopped"] ?? receipt["error"])?.objectValue ?? [:]
            let reason = failure["reason"]?.stringValue
            let detail = failure["detail"]?.stringValue ?? failure["message"]?.stringValue ?? reason ?? "The projection did not return."
            throw SenseFailure(code: reason == "cancelled" ? "cancelled" : "bad_face", message: "\(label) failed: \(detail)")
        }
        if let call = receipt["calls"]?.arrayValue?.first {
            let name = call.objectValue?["call"]?.stringValue ?? "a host call"
            throw SenseFailure(code: "bad_face", message: "\(label) attempted \(name). A face reads only its sample packet.")
        }
        do {
            let keys = try PartFace.Keys(packet: input)
            let documentRead = input.objectValue?["read"] != nil && keys.rows.values.contains { $0.read != nil }
            let face = try PartFace.decode(receipt["returned"] ?? .null, documentRead: documentRead, admitting: true)
            for block in face.sections.compactMap(\.block)
            where !["document", "form", "chart", "canvas", "leaf"].contains(block.kind) && block.composedReading == nil {
                throw PartCallError(code: "bad_face", message: "Block \(block.key) has unsupported kind \(block.kind). Use document, form, chart, "
                    + "canvas or leaf, or a composition holding its own fields: stat, gauge, table or timeline.")
            }
            let bound = try face.bound(to: keys, levers: [])
            for page in ownerPages {
                _ = try face.bound(to: keys, levers: page.levers ?? [], keyLevers: page.keyLevers ?? [])
            }
            var calls: [PartFace.Call] = []
            for row in bound.allRows {
                calls += (row.actions ?? []).compactMap(\.call)
                calls += [row.control?.call, row.read].compactMap { $0 }
            }
            for section in bound.sections {
                if let read = section.more?.read { calls.append(read) }
                if let block = section.block {
                    if block.kind == "document", block.text == nil || (block.text?.utf8.count ?? 0) > PartFace.Block.inlineByteLimit {
                        guard let read = block.read, try documentReadAllowed(read) else {
                            throw PartCallError(code: "bad_face", message: "Document \(block.key) needs inline text or a read-only action."
                                + (block.read.map { " Its read names \($0.action)." } ?? " Its key has no read."))
                        }
                    }
                    if let read = block.read { calls.append(read) }
                    if block.protected != true { calls += (block.submit ?? []).compactMap(\.call) }
                }
            }
            for action in Set(calls.map(\.action)).sorted() {
                guard try actionExists(action) else {
                    throw PartCallError(code: "bad_face", message: "The face refers to \(action), which is unavailable in the app door.")
                }
            }
        } catch {
            throw SenseFailure(code: "bad_face", message: "\(label): \(JSONValue.describe(error))")
        }
    }

    public func discard(_ candidate: Candidate, turn: Turn?) throws {
        try AbilityStore.withLock {
            if let file = try abilities.read(id: candidate.id, slot: .next), file.metadata["candidate"] != nil,
               try decode(file) == candidate {
                if try abilities.read(id: candidate.id, slot: .current) == nil {
                    try abilities.remove(id: candidate.id, turn: turn)
                } else { try abilities.remove(id: candidate.id, slot: .next, turn: turn) }
            }
        }
    }

    public func proof(_ candidate: Candidate, key: SymmetricKey) throws -> JSONValue {
        try requiredProof(existingProof(candidate, key: key))
    }

    package func proof(_ selection: Selection, key: SymmetricKey) throws -> JSONValue {
        try requiredProof(verifiedProof(selection.proof, candidate: selection.candidate, key: key))
    }

    private func requiredProof(_ value: JSONValue?) throws -> JSONValue {
        guard let proof = value else {
            throw SenseFailure(code: "stale_validation", message: "Validation proof is missing. Validate this exact candidate again.")
        }
        return proof
    }

    package func proof(_ file: AbilityStore.File, key: SymmetricKey) throws -> JSONValue {
        try proof(decode(file), key: key)
    }

    public func existingProof(_ candidate: Candidate, key: SymmetricKey?) throws -> JSONValue? {
        guard let retained = try retained(id: candidate.id, matching: { $0 == candidate }) else {
            throw SenseFailure(code: "integrity", message: "The ability version is no longer retained.")
        }
        return try verifiedProof(retained.file.metadata["proof"], candidate: candidate, key: key)
    }

    private func verifiedProof(_ value: JSONValue?, candidate: Candidate, key: SymmetricKey?) throws -> JSONValue? {
        guard let value else { return nil }
        guard let key else {
            throw SenseFailure(code: "manifest_signing_key_missing", message: """
                This candidate has a proof but its signing key is missing. Restore the original signing authority; keeping cannot replace its proof.
                """)
        }
        guard case .object(var fields) = value,
              case .string(let saved)? = fields.removeValue(forKey: "seal"),
              [JSONValue.string("owned-program-validation"), .string("owned-program-seed"), .string("owned-program-kept")].contains(fields["domain"] ?? .null),
              fields["candidate"] == .string(candidate.digest),
              fields["fixtures"] == .string(try Self.hash(candidate.fixtures)),
              fields["entry"] == .string(candidate.program.entry.rawValue),
              fields["hostRevision"] == .string(Self.hostRevision),
              fields["dependencies"] == candidate.dependencyShapes,
              bytesEqual(Data(saved.utf8), Data(try Self.seal(.object(fields), key: key).utf8)) else {
            throw SenseFailure(code: "stale_validation", message: """
                The retained validation proof is invalid or stale. Preserve it and validate this exact candidate again.
                """)
        }
        fields["seal"] = .string(saved)
        return .object(fields)
    }

    public func keep(_ candidate: Candidate, key: SymmetricKey, ownerAuthorized: Bool = false, turn: Turn?,
                     select: @escaping @Sendable (inout JSONValue) throws -> Void) async throws {
        try CapabilityLifecycle.requireWrite(turn: turn)
        try AbilityStore.withLock {
            guard try load(id: candidate.id, digest: candidate.digest) == candidate else {
                throw SenseFailure(code: "integrity", message: "Candidate changed before publication.")
            }
            guard let kind = candidate.program.storeKind else {
                throw SenseFailure(code: "bad_input", message: "This program is not an ability.")
            }
            _ = try proof(candidate, key: key)
            var rows = try abilities.registry(kind: kind)
            try select(&rows)
            try abilities.saveRegistry(rows, kind: kind, ownerAuthorized: ownerAuthorized, enabling: true, turn: turn)
        }
    }

    public static func selection(_ row: JSONValue?) -> JSONValue {
        guard case .object(let fields)? = row else { return .null }
        return .object(fields.filter { ["status", "disabledBy", "codeFingerprint", "candidateDigest", "updatedAt"].contains($0.key) })
    }

    public static func hash(_ value: JSONValue) throws -> String {
        try value.serializedSHA256()
    }

    private static func digest(program: OwnedProgram, manifest: JSONValue, fixtures: JSONValue,
                               dependencyShapes: JSONValue, prior: JSONValue) throws -> String {
        guard case .object(var fields) = try programValue(program) else { throw CancellationError() }
        fields.removeValue(forKey: "version")
        return try hash(.object(["program": .object(fields), "manifest": manifest, "fixtures": fixtures,
                                 "dependencies": dependencyShapes, "prior": prior]))
    }

    private static func programValue(_ program: OwnedProgram) throws -> JSONValue {
        guard case .object(var fields) = try JSONValue.fromEncodable(program) else { throw CancellationError() }
        fields["schema"] = program.schema
        return .object(fields)
    }

    private func value(_ candidate: Candidate) throws -> JSONValue {
        .object(["program": try Self.programValue(candidate.program), "manifest": candidate.manifest,
                 "fixtures": candidate.fixtures, "dependencyShapes": candidate.dependencyShapes, "prior": candidate.prior])
    }

    private func check(_ candidate: Candidate) throws {
        try candidate.program.validate()
        guard candidate.digest == (try Self.digest(program: candidate.program, manifest: candidate.manifest,
                fixtures: candidate.fixtures, dependencyShapes: candidate.dependencyShapes, prior: candidate.prior)) else {
            throw SenseFailure(code: "integrity", message: "Candidate identity does not match its bytes.")
        }
    }

    private func retained(id: String, in snapshot: AbilityStore.FileSnapshot? = nil,
                          including: (AbilityStore.File) -> Bool = { $0.metadata["candidate"] != nil },
                          matching: (Candidate) -> Bool) throws
        -> (slot: AbilityStore.Slot, file: AbilityStore.File, candidate: Candidate)? {
        let files = try snapshot ?? abilities.fileSnapshot().value
        var failures: [String] = []
        for slot in [AbilityStore.Slot.current, .previous, .next] {
            do {
                _ = try AbilityStore.fileName(id: id, slot: slot, pathExtension: "js")
                if let file = try files.file(id: id, slot: slot, in: abilities), including(file) {
                    let candidate = try decode(file, in: files)
                    if matching(candidate) { return (slot, file, candidate) }
                }
            } catch {
                failures.append("Ability \(id), \(slot.rawValue): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            throw SenseFailure(code: "integrity", message: failures.joined(separator: "\n"))
        }
        return nil
    }

    private static func seal(_ value: JSONValue, key: SymmetricKey) throws -> String {
        SHA256Hex.encode(HMAC<SHA256>.authenticationCode(for: try value.serializedData(pretty: false), using: key))
    }

    private func bytesEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func component(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix(".") && !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }
}
