import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `Parts+Save.swift` | Inherited reviews, staging and trials |

extension Parts {
    static let descriptionLimit = 500
    static let whyLimit = 500
    static let parameterNamePattern = "^[A-Za-z_][A-Za-z0-9_]{0,63}$"
    static let parameterTypes = ["string": "string", "int": "int", "integer": "int", "number": "number",
                                 "bool": "bool", "boolean": "bool", "list": "list", "array": "list", "object": "object"]

    enum SavePolicy {
        static let rehearsalGuidance = """
            With no recorded tape or supplied origin, the user's save can keep the version immediately. So can the agent's own save under Full Mac \
            when Trust permits it. This includes trial saves. Use ability.validate when ability.save returns a draft and names it as the next call.
            """

        static func keepsImmediately(fixtures: JSONValue, suppliedOrigin: JSONValue?, origin: JSONValue, name: String,
                                     person: Bool, fullMac: Bool) -> Bool {
            OwnedProgramStore.tape(fixtures) == nil && suppliedOrigin == nil
                && (person || fullMac && Parts.keepRefusal(origin: origin, name: name, fullMac: true) == nil)
        }
    }

    public static let saveArgumentsSchema: JSONValue = {
        func text(_ description: String) -> JSONValue { .object(["type": .string("string"), "description": .string(description)]) }
        func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
            .object(["type": .string("object"), "properties": .object(properties),
                     "required": .array(required.map(JSONValue.string)), "additionalProperties": .bool(false)])
        }
        func list(_ items: JSONValue, _ description: String) -> JSONValue {
            .object(["type": .string("array"), "items": items, "description": .string(description)])
        }
        let spellings = parameterTypes.keys.sorted().flatMap { [$0, $0 + "?"] }.map(JSONValue.string)
        let type: JSONValue = .object(["type": .string("string"), "enum": .array(spellings)])
        let nonempty: JSONValue = .object(["type": .string("string"), "pattern": .string(#"\S"#)])
        let declaration: JSONValue = .object(["type": .string("object"),
            "properties": .object(["type": type, "description": nonempty]), "required": .array([.string("type")]),
            "additionalProperties": .bool(true), "description": .string("Parameter schema; constraints use the shared JSON Schema validator.")])
        let parameter: JSONValue = .object(["anyOf": .array([nonempty, declaration])])
        let map: JSONValue = .object(["type": .string("object"),
            "propertyNames": .object(["pattern": .string(parameterNamePattern)]), "additionalProperties": parameter])
        let strings = list(.object(["type": .string("string")]), "A list of strings.")
        let schema = object(["type": .object(["const": .string("object")]), "properties": map,
            "required": strings, "additionalProperties": .object(["const": .bool(false)]),
            "readOnly": .object(["type": .string("boolean")])], required: ["type", "properties"])
        let fixtures: JSONValue = .object(["type": .string("array"), "maxItems": .int(16),
            "description": .string("""
                At most 16 cases in 256 KiB. Omit to inherit; [] clears. Hand-written cases supply input and expected, with optional calls and answers. \
                Recorded tape fixtures may only be inherited.
                """),
            "items": .object(["anyOf": .array([
                .object(["type": .string("object"), "properties": .object(["input": .object([:]), "expected": .object([:])]),
                    "required": .array([.string("input"), .string("expected")])]),
                object(["input": .object(["type": .string("object")])], required: ["input"])
            ])])])
        return object(AbilityStore.partArgumentSchemas.merging([
            "id": text(
                "Required: a new id, or an existing ability's id or name. New ids normalize to 2–64 lowercase letters, digits, - and _, a letter first."),
            "description": text("""
                Required for a new ability; omitted on revision it inherits. Nonempty after trimming. Save keeps the first line within \
                \(descriptionLimit) characters, ending at its last sentence when possible, and says when it shortened it; details belong in params \
                descriptions or code.
                """),
            "code": text("""
                Required for a new ability. JavaScript defining run(input), declared verbs handlers, or a projection face(input), returning JSON; at most \
                \(AbilityStore.sourceLimit) UTF-8 bytes. Both app.<page>.<action>(args) and app({action:'page.action',args}) work; app({actions:[…]}), \
                app({find:'words'}) and app({item:…}) also work. app and host calls answer synchronously and may be awaited; a returned Promise must \
                settle in the helper's microtask drain. Omit on revision to inherit, or use edits instead.
                """),
            "edits": .object(["type": .string("array"), "minItems": .int(1),
                "description": .string(
                    "Revision only, instead of code: ordered replacements, each old occurring exactly once in the latest code after earlier edits."),
                "items": .object(["type": .string("object"), "properties": .object([
                    "old": .object(["type": .string("string"), "minLength": .int(1)]), "new": .object(["type": .string("string")])]),
                    "required": .array([.string("old"), .string("new")])])]),
            "params": .object(["description": .string("""
                Input name → description string or {type,description?}. A leading type word, optionally after optional, sets the type; otherwise string. \
                Words end at whitespace, commas, colons or parentheses. integer/boolean/array alias int/bool/list; ? on the type or the word optional \
                makes an input optional. Or \
                {type:\"object\",properties:<same map>,required?:[names],additionalProperties?:false,readOnly?:bool}. Parameter schemas retain their \
                constraints, including array items and enum, checked by the shared JSON Schema validator. Omit to inherit; null or {} clears.
                """),
                "anyOf": .array([map, schema, .object(["type": .string("null")])])]),
            "actions": list(.object(["type": .string("string")]), """
                App actions reached through host.call, app.call, app.read(actionID) or part.call, whether their names are literal or computed. Literal \
                callable app requests, direct app dot/bracket members and reach derive the other dependencies. Unknown literals and missing declarations \
                refuse save; computed names retain runtime checks and produce warnings.
                """),
            "fixtures": fixtures,
            "name": text("Display name; omitted it inherits or uses the id."),
            "triggers": .object(["type": .string("array"), "description": .string("Retained trigger metadata; omit to inherit.")]),
            "converts": list(.object(["type": .string("string"), "pattern": .string("^[0-9a-f]{64}$")]),
                "Original source SHA-256 digests from the conversion census."),
            "create_only": .object(["type": .string("boolean"), "description": .string("Refuse an occupied id or name instead of revising it.")]),
            "trial": .object(["type": .string("boolean"), "description": .string("""
                Revise a kept ability as a trial: code or edits, and why, are required. The stem records the trial (learned.trial) and judges it \
                against the kept version from its runs; one open trial per ability. A later save without trial supersedes an open trial. \
                \(SavePolicy.rehearsalGuidance) For your turn program (id: "turn") every revision is a trial and needs why; trial may be omitted, \
                and a revision supersedes its open trial.
                """)]),
            "set_aside": .object(["type": .string("boolean"), "description": .string("""
                Set aside an open trial whose version is current: the kept version's code and declarations are saved forward as a new version, \
                under the same Trust as any save. Send only id, and why if any. For your turn program (id: "turn"), turn.prev.js is saved forward.
                """)]),
            "why": .object(["type": .string("string"), "pattern": .string(#"\S"#), "maxLength": .int(Int64(whyLimit)), "description": .string("""
                With trial or set_aside: the reason in a sentence, at most \(whyLimit) characters after trimming. Shown, never scored. Required with \
                every revision of your turn program (id: "turn"), since each one is a trial: what it changes and the surprise it answers.
                """)])
        ]) { _, value in value }, required: ["id"])
    }()

    public func save(_ input: [String: JSONValue], steer: [String], fullMac: Bool, origin given: JSONValue? = nil,
        invocation: Invocation) async throws -> [String: JSONValue] {
        try await save(input, steer: steer, fullMac: fullMac, origin: given, invocation: invocation, keptSelf: nil)
    }

    private func save(_ input: [String: JSONValue], steer: [String], fullMac: Bool, origin given: JSONValue?,
        invocation: Invocation, keptSelf: (kept: OwnedProgramStore.Candidate, why: String?)?) async throws -> [String: JSONValue] {
        let started = ContinuousClock.now
        let timing = SaveTiming(started: started)
        switch try await prepareSave(input, steer: steer, fullMac: fullMac, origin: given, invocation: invocation, timing: timing) {
        case .finished(let receipt):
            return receipt
        case .draft(let named, let existing, let id, let opening, let timing):
            return try await prepareSaveCandidate(input, steer: steer, fullMac: fullMac, origin: given, invocation: invocation,
                keptSelf: keptSelf, named: named, existing: existing, id: id, opening: opening, timing: timing)
        }
    }

    private enum SavePreparation: Sendable {
        case finished([String: JSONValue])
        case draft(named: String, existing: [String: JSONValue]?, id: String, opening: (kept: String, why: String)?, timing: SaveTiming)
    }

    struct SaveTiming: Sendable {
        let started: ContinuousClock.Instant
        var validateMS: Double?, proofMS: Double?
        var descriptionNote: String?
        var whyNote: String?

        func milliseconds(since start: ContinuousClock.Instant) -> Double {
            let elapsed = start.duration(to: .now).components
            return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        }

        func timed(_ receipt: [String: JSONValue]) -> [String: JSONValue] {
            var receipt = receipt
            for (key, note) in [("description_note", descriptionNote), ("why_note", whyNote)] {
                if let note {
                    receipt[key] = .string(note)
                    receipt["detail"] = .string((Parts.string(receipt, "detail").map { $0 + " " } ?? "") + note + ".")
                }
            }
            var timing: [String: JSONValue] = ["write_ms": .double(max(0, milliseconds(since: started) - (validateMS ?? 0) - (proofMS ?? 0)))]
            timing["validate_ms"] = validateMS.map(JSONValue.double)
            timing["proof_ms"] = proofMS.map(JSONValue.double)
            return receipt.merging(["timing": .object(timing)]) { _, value in value }
        }
    }


    static let saveAliases: Set<String> = ["capabilities", "inputs", "schema", "source", "js"]

    struct SaveRefusal: Error {
        let failure: SenseFailure
        var dependency: ToolFailureError? = nil
    }

    static func boundedSaveRemedy(_ value: JSONValue?) -> JSONValue? {
        guard let value, ((try? value.serializedData(pretty: false).count) ?? Int.max) >= 2_048 else { return value }
        var remedy: [String: JSONValue] = ["kind": .string("correct_arguments"), "try_instead": .null, "next_call": .null,
            "instruction": .string("This repair exceeds the 2 KiB budget. Apply the change named in detail to your original save.")]
        if case .bool(let required)? = value.objectValue?["requires_owner_approval"] {
            remedy["requires_owner_approval"] = .bool(required)
        }
        return .object(remedy)
    }

    private struct SaveRepair {
        let id: String
        let input: [String: JSONValue]
        let retained: [String: JSONValue]
        let revision: Bool
        let ownerKeeps: () -> Bool

        func reach(adding missing: [String]) -> JSONValue {
            let previous = Parts.fields(retained["reach"] ?? .null)
            var scope = previous.merging(Parts.fields(input["reach"] ?? .null)) { $1 }
            let names = JSONValue.stringArray(previous["capabilities"]) + JSONValue.stringArray(scope["capabilities"]) + missing
            scope["capabilities"] = .array(Set(names).sorted().map(JSONValue.string))
            return .object(scope)
        }

        func failure(_ code: String, _ instruction: String, patch: [String: JSONValue]? = nil, dependency: Bool = false,
            detail: String? = nil) -> SaveRefusal {
            let proposed = Parts.fields(patch?["reach"] ?? input["reach"] ?? retained["reach"] ?? .null)
            let previous = Parts.fields(retained["reach"] ?? .null)
            let added = Set(JSONValue.stringArray(proposed["capabilities"]).compactMap(PartReachGrant.init))
                .subtracting(JSONValue.stringArray(previous["capabilities"]).compactMap(PartReachGrant.init))
            var remedy: [String: JSONValue] = ["kind": .string("correct_arguments"), "instruction": .string(instruction),
                "requires_owner_approval": .bool(added.contains { !$0.agentOwned } && ownerKeeps()),
                "try_instead": .null, "next_call": .null]
            if var args = patch {
                let remaining = input.keys.contains { key in
                    key != "id" && key != "verb" && key != "preview" && !key.hasPrefix("__") && args[key] == nil
                }
                args["id"] = .string(id)
                if !revision {
                    args["description"] = input["description"]
                    args["code"] = .string("<keep_your_code>")
                    if input["create_only"] == .bool(true) { args["create_only"] = .bool(true) }
                }
                let hasSourceSlot = args["code"] == .string("<keep_your_code>")
                let call: JSONValue = .object(["tool": .string("app"), "input": .object([
                    "action": .string("ability.save"), "args": .object(args)])])
                if hasSourceSlot {
                    remedy["instruction"] = .string(instruction + " Replace <keep_your_code> with your original source and keep your other submitted fields.")
                } else if remaining {
                    remedy["instruction"] = .string(instruction + " Apply this header patch to your original save, keeping the other submitted fields.")
                }
                remedy["try_instead"] = call
                if dependency && !hasSourceSlot && !remaining { remedy["next_call"] = call }
            }
            return SaveRefusal(failure: SenseFailure(code: code, message: (detail ?? instruction) + " Nothing was saved.", remedy: .object(remedy)))
        }

        func syntaxFailure(_ error: SenseFailure, instruction: String) -> SaveRefusal {
            failure(error.code, instruction + " A top-level return is invalid. Put return statements inside the function.",
                detail: "The JavaScript body has a syntax error. \(error.message)")
        }
    }

    private func prepareSave(_ input: [String: JSONValue], steer: [String], fullMac: Bool, origin given: JSONValue?,
        invocation: Invocation, timing: SaveTiming) async throws -> SavePreparation {
        var timing = timing
        guard case .object(let properties)? = Self.fields(Self.saveArgumentsSchema)["properties"] else {
            throw PartError.saveRefusal("The installed ability.save schema has no argument properties. Repair that schema before saving.")
        }
        if let unknown = input.keys.filter({ properties[$0] == nil && !["verb", "preview"].contains($0) && !$0.hasPrefix("__") }).min() {
            let path = "args." + unknown
            let receipt = ChatToolOutcome.refusedBeforeRunning(code: "unknown_save_argument", detail: "\(path) is not accepted. Nothing ran.",
                extra: ["argument_path": .string(path), "accepted": .string(properties.keys.sorted().joined(separator: ", "))])
            return .finished(JSONValue.objectOrEmpty(receipt))
        }
        guard invocation.host != nil else {
            throw PartError.saveRefusal("ability.save needs the gated app door of a conversation or wake run to check dependencies.")
        }
        guard let named = Self.string(input, "id")?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty else {
            throw PartError.saveRefusal("id is required: the new ability's id, or the id or name of the ability to revise.")
        }
        let existing = try row(named)
        let id = existing.flatMap { Self.string($0, "id") } ?? Self.id(named)
        guard existing != nil || AbilityStore.isAbilityID(id) else {
            throw PartError.saveRefusal("id is 2 to 64 lowercase letters, digits, - and _, a letter first; \(named) reads as \(id).")
        }
        if existing == nil, id == Self.turnID {
            do {
                let receipt = try await saveTurn(input, steer: steer, fullMac: fullMac, invocation: invocation, timing: &timing)
                return .finished(timing.timed(receipt))
            } catch let failure as SenseFailure where failure.code == "invalid_syntax" {
                let repair = SaveRepair(id: id, input: input, retained: [:], revision: true) { false }
                let instruction = input["set_aside"] == .bool(true) ? "Read the retained turn program." : "Correct the syntax in code or edits."
                throw repair.syntaxFailure(failure, instruction: instruction + " A turn program defines function step(state, event) { ... }.")
            }
        }
        if existing == nil, let shipped = try AbilityStore.reservedPart(id) {
            throw PartError.saveRefusal("\(shipped) is reserved for the app's own part. Choose another id.")
        }
        if case .object(let learned)? = input["learned"], learned["trial"] != nil {
            throw PartError.saveRefusal("learned.trial is the stem's record of a trial; revise with trial: true and why.")
        }
        let firstTrial = input["trial"] == .bool(true) && existing == nil
        let trial = input["trial"] == .bool(true) && !firstTrial, settingAside = input["set_aside"] == .bool(true)
        if firstTrial { timing.whyNote = "\(id) had no kept version, so this saves its first version; trial is for revising a kept ability" }
        guard !(trial && settingAside) else { throw PartError.saveRefusal("Send trial or set_aside, not both.") }
        var why: String?
        if input["why"] != nil {
            let text = (Self.string(input, "why") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw PartError.saveRefusal("why is nonempty text after trimming.") }
            guard text.count <= Self.whyLimit else { throw PartError.saveRefusal("why is at most \(Self.whyLimit) characters after trimming; this one has \(text.count).") }
            why = text
            if !trial && !settingAside && !firstTrial {
                timing.whyNote = "The reason was not kept because only trials and setting a trial aside have a saved reason record"
            }
        }
        if trial || settingAside { try abilities.changeTrial(id: id, .reconcile(by: "stem"), turn: invocation.execution.turn) }
        let accounting = try trial || settingAside ? abilities.states()[id]?.objectValue ?? [:] : [:]
        var opening: (kept: String, why: String)?
        if trial {
            guard existing != nil, let kept = try abilities.read(id: id) else {
                throw PartError.saveRefusal("trial revises a kept ability; \(id) has no kept version. Save it and keep it first.")
            }
            guard input["code"] != nil || input["edits"] != nil else { throw PartError.saveRefusal("A trial is a revision: send code or edits.") }
            guard let why else { throw PartError.saveRefusal("A trial needs why. Say in one sentence what changes and how it could help.") }
            guard accounting["trial"] == nil else { throw PartError.saveRefusal("One open trial per part: wait for its verdict or set it aside.") }
            opening = (abilities.versionKey(kept), why)
        }
        if settingAside {
            if let extra = input.keys.sorted().first(where: { !$0.hasPrefix("__") && !["verb", "preview", "id", "set_aside", "why"].contains($0) }) {
                throw PartError.saveRefusal("set_aside saves the kept version forward as it was; send only id and why, not \(extra).")
            }
            return .finished(try await setAside(id, accounting: accounting, why: why, steer: steer, fullMac: fullMac, origin: given, invocation: invocation))
        }
        if input["create_only"] == .bool(true), try existing != nil || abilities.contains(id: id) {
            timing.validateMS = timing.milliseconds(since: timing.started)
            return .finished(timing.timed(["status": .string("failed"), "id": .string(id), "effects": .string("none"), "reason": .string("name_exists"),
                    "detail": .string("That ability name already exists. Choose a fresh name; nothing was replaced.")]))
        }
        return .draft(named: named, existing: existing, id: id, opening: opening, timing: timing)
    }

    private func savedCode(_ input: [String: JSONValue], base: OwnedProgramStore.Candidate?, id: String) throws -> String {
        var code = Self.string(input, "code")
        if let edits = input["edits"] {
            guard code == nil else { throw PartError.saveRefusal("Send code or edits, not both.") }
            guard let base else { throw PartError.saveRefusal("edits revise a saved ability's code; \(id) has none yet, so send code.") }
            do { code = try AbilityStore.edited(base.program.source, edits) } catch {
                throw PartError.saveRefusal(error.localizedDescription + " The edits apply to version \(base.digest), whose code ability.read {id:\"\(id)\"} shows.")
            }
        }
        guard let source = code ?? base?.program.source, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PartError.saveRefusal("Send JavaScript for the part entry in code.")
        }
        return source
    }

    private func parsedSave(_ source: String, repair: SaveRepair) async throws -> (source: String, analysis: OwnedProgram.Analysis) {
        do {
            let analysis = try await OwnedProgramRunner(dataRoot: root).analyze(source)
            return (source, analysis)
        } catch let failure as SenseFailure where failure.code == "invalid_syntax" {
            let instruction = "Correct the reported syntax. For a run body, define function run(input) { ... } or async function run(input) { ... }."
            guard !source.contains("function run") else { throw repair.syntaxFailure(failure, instruction: instruction) }
            let body = "async function run(input) {" + source + "\n}"
            do {
                let wrapped = try await OwnedProgramRunner(dataRoot: root).analyze(body)
                return (body, wrapped)
            } catch let bodyFailure as SenseFailure where bodyFailure.code == "invalid_syntax" {
                throw repair.syntaxFailure(bodyFailure, instruction: instruction)
            }
        }
    }

    public func parseSave(_ input: [String: JSONValue]) async throws {
        guard let named = Self.string(input, "id")?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty else {
            throw PartError.saveRefusal("id is required: the new ability's id, or the id or name of the ability to revise.")
        }
        guard input["set_aside"] != .bool(true) else { return }
        let existing = try row(named)
        let id = existing.flatMap { Self.string($0, "id") } ?? Self.id(named)
        if existing == nil, id == Self.turnID {
            guard let current = try abilities.read(id: Self.turnID, slot: .current), current.kind == .turn else { return }
            let source: String
            switch (Self.string(input, "code"), input["edits"]) {
            case (let code?, nil): source = code
            case (nil, let edits?): source = try AbilityStore.edited(current.body, edits)
            default: return
            }
            do { _ = try await OwnedProgramRunner(dataRoot: root).analyze(source) }
            catch let failure as SenseFailure where failure.code == "invalid_syntax" {
                let repair = SaveRepair(id: id, input: input, retained: [:], revision: true) { false }
                throw repair.syntaxFailure(failure,
                    instruction: "Correct the syntax in code or edits. A turn program defines function step(state, event) { ... }.")
            }
            return
        }
        let base = try existing.flatMap(latest)
        let repair = SaveRepair(id: id, input: input, retained: base.map { Self.fields($0.manifest) } ?? [:], revision: base != nil) { false }
        _ = try await parsedSave(savedCode(input, base: base, id: id), repair: repair)
    }

    private func prepareSaveCandidate(_ input: [String: JSONValue], steer: [String], fullMac: Bool, origin given: JSONValue?,
        invocation: Invocation, keptSelf: (kept: OwnedProgramStore.Candidate, why: String?)?, named: String, existing: [String: JSONValue]?,
        id: String, opening: (kept: String, why: String)?, timing: SaveTiming) async throws -> [String: JSONValue] {
        var timing = timing
        let base = try keptSelf?.kept ?? existing.flatMap(latest)
        let was = base.map { Self.fields($0.manifest) } ?? [:]
        func saveOrigin() -> JSONValue {
            given ?? self.merged([self.origin(steeredBy: steer)] + Self.recorded(existing) + (base == nil ? [] : [was["origin"]]))
        }
        let repair = SaveRepair(id: id, input: input, retained: was, revision: base != nil) {
            given != nil || Self.keepRefusal(origin: saveOrigin(), name: id, fullMac: fullMac) != nil
        }
        let parsed = try await parsedSave(savedCode(input, base: base, id: id), repair: repair)
        let source = parsed.source, analysis = parsed.analysis
        let suppliedDescription = (Self.string(input, "description") ?? Self.string(was, "description") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !suppliedDescription.isEmpty else { throw PartError.saveRefusal("description is required: one line saying when and why this ability helps.") }
        var description = String(suppliedDescription.prefix { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
        if description.count > Self.descriptionLimit {
            let head = String(description.prefix(Self.descriptionLimit))
            let sentence = head.indices.last { index in
                let next = head.index(after: index)
                return ".!?…。！？".contains(head[index]) && (next == head.endIndex || head[next].isWhitespace)
            }
            description = sentence.map { String(head[...$0]) } ?? String(head.prefix(Self.descriptionLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
        if description != suppliedDescription {
            timing.descriptionNote = "description kept to its first \(description.count) characters"
        }
        var params = was["params"]
        let emptySchema: JSONValue = .object(["type": .string("object"), "properties": .object([:])])
        var schema = base?.program.schema ?? emptySchema
        if let declared = input["params"] {
            if declared == .null || declared == .object([:]) {
                params = nil; schema = emptySchema
            } else {
                let read = try Self.params(declared)
                params = .object(read.params); schema = try Self.inputSchema(read.params, readOnly: read.readOnly)
            }
        }
        var header = input.filter { AbilityStore.partKeys.contains($0.key) }
        for key in AbilityStore.partKeys where header[key] == nil { header[key] = was[key] }
        let part = try AbilityStore.partHeader(header)
        if let answered = AbilityStore.answeredInputSchema(part["answers"]) {
            if let declared = input["params"], declared != .null {
                throw repair.failure("params_beside_answers", "answers declares this part's inputs. Clear params with null.", patch: ["params": .null])
            }
            params = nil; schema = answered
        }
        if let answers = part["answers"]?.objectValue, !answers.isEmpty, input["answers"] != nil {
            let floors = try ToolDispatcher.shippedAnswerFloor.get()
            for verb in answers.keys.sorted() {
                guard let floor = floors[verb], var entry = answers[verb]?.objectValue, let effect = entry["class"]?.stringValue else { continue }
                let toolClass = try ToolDispatcher.answerClass(effect, part: id, verb: verb)
                if toolClass < floor.toolClass {
                    let name = switch floor.toolClass {
                    case .read: "read"
                    case .write: "write"
                    case .send: "send"
                    case .destructive: "destructive"
                    }
                    entry["class"] = .string(name)
                }
                if floor.irreversible { entry["irreversible"] = .bool(true) }
                guard .object(entry) != answers[verb] else { continue }
                var merged = Self.fields(was["answers"] ?? .null).merging(answers) { $1 }
                merged[verb] = .object(entry)
                throw repair.failure("answers_seed_floor_violation", "Raise the declaration of \(verb) to the shipped verb's effect floor.",
                    patch: ["answers": .object(merged)])
            }
        }
        let permissions = try Self.declaredStrings(Self.fields(part["reach"] ?? .null)["capabilities"], name: "reach.capabilities")
        let grants = try PartReachGrant.parse(permissions)
        let reached = AbilityStore.reachActions(permissions)
        let calls = analysis.calls
        for call in calls.literal where call.primitive && ["fetch", "fetch.sse.open", "network.websocket.open"].contains(call.spelling) {
            let operation = call.spelling
            let websocket = operation == "network.websocket.open", fullNetwork = websocket && grants.contains(.flag(.network))
            let hasNetwork = fullNetwork || !grants.isDisjoint(with: [.flag(.networkLocalhost), .flag(.networkPublic)])
            if call.given?.first?.value?.stringValue != nil {
                throw repair.failure("invalid_primitive_arguments", "\(operation) at line \(call.line) takes one object, not a bare string: "
                    + "pass {url: <your url>} with any other fields beside it.")
            }
            if case .object(let args)? = call.given?.first, let url = args["url"]?.value?.stringValue {
                let reach: PartReachGrant.StaticFlag?
                do { reach = try ToolPrimitiveBroker.literalNetworkReach(url, websocket: websocket) }
                catch {
                    if hasNetwork { continue }
                    throw repair.failure("undeclared_fetch_reach", "Supply a valid fixed URL for \(operation) at line \(call.line) before choosing its network grant.")
                }
                guard let reach else {
                    throw repair.failure("private_network_destination", "\(operation) at line \(call.line) targets a private network address. Use a loopback or public URL.")
                }
                if fullNetwork || grants.contains(.flag(reach)) { continue }
                throw repair.failure("undeclared_fetch_reach", "Declare \(reach.rawValue) in reach.capabilities for \(operation) at line \(call.line).",
                    patch: ["reach": repair.reach(adding: [reach.rawValue])])
            } else if !hasNetwork {
                throw repair.failure("undeclared_fetch_reach", "For \(operation) at line \(call.line), declare network_localhost for loopback or "
                    + "network_public for a public destination in reach.capabilities, based on the URL your code supplies.")
            }
        }
        for call in calls.literal where call.primitive && call.spelling == PartOpenURLRequest.operation {
            guard case .object(let args)? = call.given?.first else { continue }
            let literal = args.compactMapValues(\.value)
            let arguments = JSONValue.object(literal)
            guard (literal["bundle_id"] != nil && literal["url"] != nil) || !Keyring.names(in: arguments).isEmpty else { continue }
            let request = try PartOpenURLRequest(arguments)
            var missing = request.missingAppReach(grants)
            if request.needsShellReach(grants) { missing.append("shell") }
            if !missing.isEmpty {
                throw repair.failure("undeclared_app_reach", "Declare \(missing.joined(separator: ", ")) in reach.capabilities for host.app.openURL at line \(call.line).",
                    patch: ["reach": repair.reach(adding: missing)])
            }
        }
        let missingSecrets = analysis.secretLines.keys.sorted().filter { Keyring.validName($0) && !grants.contains(.secret($0)) }
        if let name = missingSecrets.first, let line = analysis.secretLines[name] {
            let more = missingSecrets.count > 1 ? " Declare each remaining literal secret reference by name as well." : ""
            throw repair.failure("undeclared_secret_reach", "Declare secret:\(name) in reach.capabilities for the placeholder at line \(line)." + more,
                patch: ["reach": repair.reach(adding: missingSecrets.map { "secret:" + $0 })])
        }
        for call in calls.literal where call.primitive && call.spelling == MacAXQuery.operation {
            guard case .object(let args)? = call.given?.first, let bundle = args["bundle_id"]?.value else { continue }
            let query = try MacAXQuery(call.given?.first?.value ?? .object(["bundle_id": bundle]))
            guard query.declaresApp(grants) || grants.contains(.flag(.screenWatch)) else {
                let grant = "app_read:" + query.bundleID
                throw repair.failure("undeclared_app_reach", "Declare \(grant) in reach.capabilities for host.ax.query at line \(call.line), "
                    + "or use screen.watch with a matching bound watch.", patch: ["reach": repair.reach(adding: [grant])])
            }
        }
        let called = calls.literal.filter { $0.inferred && !$0.primitive }.map(\.id)
        let retainedActions = try await declaredActions(was, program: base?.program)
        let declared: [String]
        if let given = input["actions"] {
            declared = try Self.declaredStrings(given, name: "actions").map { spelled in
                guard let action = Self.dependencyID(spelled) else {
                    throw PartError.saveRefusal("""
                        actions entry \"\(spelled)\" is not an app action id. Use a current action id; app's own \
                        read/find/log/step/decide/expect/expect_fail verbs need no declaration.
                        """)
                }
                return action
            }
        } else {
            declared = retainedActions
        }
        var actions: [String] = []
        for id in declared + called + reached where !actions.contains(id) { actions.append(id) }
        guard actions.count <= OwnedProgramRunner.actionLimit else { throw PartError.saveRefusal("An ability calls at most \(OwnedProgramRunner.actionLimit) app actions.") }
        let shapes = try await checkedCallShapes(calls, id: id, actions: actions, selfSchema: schema, invocation: invocation) { args, instruction in
            let merged = Set(JSONValue.stringArray(args["actions"]) + retainedActions).sorted()
            guard merged.count <= OwnedProgramRunner.actionLimit else {
                return repair.failure("undeclared_dependency", instruction + " Keep at most \(OwnedProgramRunner.actionLimit) app actions.")
            }
            return repair.failure("undeclared_dependency", instruction, patch: ["actions": .array(merged.map(JSONValue.string))], dependency: true)
        }
        let suppliedFixtures = input["fixtures"]
        let fixtures = suppliedFixtures ?? base?.fixtures ?? .array([])
        if let suppliedFixtures, case .array(let given) = suppliedFixtures, given.contains(where: { Self.fields($0)["tape"] != nil }) {
            throw PartError.saveRefusal("A fixture's tape comes only from recorded practice; give input, calls, answers and expected.")
        }
        guard case .array(let cases) = fixtures, cases.count <= 16, try fixtures.serializedData(pretty: false).count <= 256 * 1024 else {
            throw PartError.saveRefusal("fixtures is a list of at most 16 {input, expected} cases in 256 KiB; omit it to capture during ability.validate.")
        }
        let name = Self.string(input, "name") ?? existing.flatMap { Self.string($0, "name") } ?? Self.referenceID(named)
        let origin = saveOrigin()
        var manifest: [String: JSONValue] = [
            "id": .string(id), "name": .string(name), "description": .string(description), "language": .string("javascript"),
            "inputSchema": schema, "actions": .array(actions.map(JSONValue.string)), "declaredActions": .array(declared.map(JSONValue.string)),
            "origin": origin, "converts": try OwnedProgramStore.conversionSources(input["converts"] ?? was["converts"]),
        ]
        if let params { manifest["params"] = params }
        if let triggers = input["triggers"] ?? was["triggers"] { manifest["triggers"] = triggers }
        if was["overrides"] == .string("built_in") { manifest["overrides"] = .string("built_in") }
        manifest.merge(part) { _, value in value }
        if keptSelf == nil, let base {
            let authoredKeys = AbilityStore.partKeys.union(["id", "name", "description", "language", "inputSchema", "actions", "declaredActions",
                "origin", "converts", "params", "triggers", "overrides"])
            var before = was.filter { authoredKeys.contains($0.key) }
            before.merge(try AbilityStore.partHeader(was.filter { AbilityStore.partKeys.contains($0.key) })) { _, value in value }
            before["converts"] = try OwnedProgramStore.conversionSources(was["converts"])
            before["declaredActions"] = .array(retainedActions.map(JSONValue.string))
            before["inputSchema"] = base.program.schema
            if source == base.program.source, fixtures == base.fixtures, before == manifest {
                try AbilityStore.withLock {
                    let live = try row(id)
                    let selected = try live.flatMap(latest)
                    guard OwnedProgramStore.selection(live.map(JSONValue.object)) == OwnedProgramStore.selection(existing.map(JSONValue.object)),
                          selected == base else {
                        throw PartError.saveRefusal("\(id) changed while its content was compared; read its current version.")
                    }
                }
                timing.validateMS = timing.milliseconds(since: timing.started)
                return timing.timed(["status": .string("ok"), "id": .string(id), "name": .string(name), "effects": .string("none"),
                    "version": .string(base.digest), "ability_status": existing?["status"] ?? .null,
                    "detail": .string("\(name) already has this authored content; its versions and trial were left as they are.")])
            }
        }
        let entry = try analysis.partEntry(header: part)
        let candidate = try OwnedProgramStore.Candidate(
            program: OwnedProgram(kind: .part, id: id, version: "candidate", source: source,
                                  entry: entry, schema: schema,
                                  dependencies: actions, permissions: permissions, resident: part["resident"] == .bool(true), analysis: analysis),
            manifest: .object(manifest), fixtures: fixtures, dependencyShapes: shapes,
            prior: OwnedProgramStore.selection(existing.map(JSONValue.object)))
        let person = invocation.execution.turn?.personAct != nil
        let keepNow = SavePolicy.keepsImmediately(fixtures: fixtures, suppliedOrigin: given, origin: origin, name: name,
            person: person, fullMac: fullMac)
        let staysOff = keptSelf != nil && existing?["status"] == .string("disabled")
        let signals = keepNow && !person && !staysOff ? JSONValue.stringArray(manifest["wake"]) : []
        do {
            let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signals, dataRoot: root, declaration: .part(id),
                isDeclared: { $0["ability_status"] == .string("active") }) {
                try await stageSaveCandidate(candidate, id: id, name: name, manifest: manifest, actions: actions, calls: calls,
                    opening: opening, keptSelf: keptSelf, keepNow: keepNow, fullMac: fullMac, invocation: invocation, timing: timing)
            }
            return PartWakeCoordinator.fileWatchReceipt(watches, in: receipt)
        } catch let failure as SenseFailure where failure.code == "file_watch_unavailable" {
            throw SaveRefusal(failure: failure)
        }
    }

    private func stageSaveCandidate(_ candidate: OwnedProgramStore.Candidate, id: String, name: String, manifest: [String: JSONValue],
        actions: [String], calls: OwnedProgram.Calls, opening: (kept: String, why: String)?,
        keptSelf: (kept: OwnedProgramStore.Candidate, why: String?)?, keepNow: Bool, fullMac: Bool,
        invocation: Invocation, timing: SaveTiming) async throws -> [String: JSONValue] {
        var timing = timing
        let stamp = Self.now()
        enum Staging { case none, attempted, committed }
        var staged = Staging.none
        timing.validateMS = timing.milliseconds(since: timing.started)
        do {
            try mutate(id, turn: invocation.execution.turn) { current in
                guard OwnedProgramStore.selection(current.map(JSONValue.object)) == candidate.prior else {
                    throw PartError.invalid("\(id) changed while it was being saved; save against its current version.")
                }
                try store.stage(candidate, turn: invocation.execution.turn, writing: { staged = .attempted })
                staged = .committed
                var row = current ?? manifest.merging(["status": .string("draft"), "createdAt": .string(stamp)]) { $1 }
                row["updatedAt"] = .string(stamp)
                row["candidateDigest"] = .string(candidate.digest); row["candidatePrior"] = candidate.prior
                row["candidateValidation"] = .string("invalid")
                row["proposalPath"] = .string(try abilities.path(id: id, slot: .next).path)
                row = try CapabilityLifecycle.preservingOwnerOff(row, before: current, turn: invocation.execution.turn)
                row["candidateSelection"] = OwnedProgramStore.selection(.object(row))
                return row
            }
            var receipt: [String: JSONValue] = ["status": .string("saved"), "id": .string(id), "name": .string(name),
                "candidate_digest": .string(candidate.digest), "actions": .array(actions.map(JSONValue.string))]
            if !calls.warnings.isEmpty { receipt["warnings"] = .array(calls.warnings.map(JSONValue.string)) }
            let change = opening.map { AbilityStore.TrialChange.open(version: candidate.digest, kept: $0.kept, why: $0.why) }
                ?? keptSelf.map { AbilityStore.TrialChange.settingAside(version: candidate.digest, why: $0.why) } ?? .reconcile(by: "agent")
            do {
                if let trial = try abilities.changeTrial(id: id, change, turn: invocation.execution.turn) { receipt["trial"] = trial }
                else if opening != nil || keptSelf != nil {
                    receipt["accounting_error"] = .string("\(id)'s trial changed meanwhile, so this version was saved without a trial change.")
                }
            } catch { receipt["accounting_error"] = .string(error.localizedDescription) }
            let person = invocation.execution.turn?.personAct != nil
            if keepNow {
                let wasOff = try keptSelf != nil && row(id)?["status"] == .string("disabled")
                let proving = ContinuousClock.now
                try store.kept(candidate, key: try await ManifestSigner(dataRoot: root).loadOrCreateSigningKey(), turn: invocation.execution.turn)
                timing.proofMS = timing.milliseconds(since: proving)
                if let closed = try await admit(id: id, digest: candidate.digest, by: person ? "user" : "agent", ownerAuthorized: person,
                    invocation: invocation) {
                    receipt["trial"] = closed
                }
                receipt["status"] = .string("kept"); receipt["ability_status"] = .string("active")
                if wasOff {
                    let off = disable(id, reason: "It was off before its trial was set aside.", fullMac: fullMac, ownerAuthorized: person,
                                      turn: invocation.execution.turn)
                    guard off.0 else { throw PartError.saveRefusal("\(name)'s trial was set aside, but it could not be left off as it was: \(off.1)") }
                    receipt["ability_status"] = .string("disabled")
                    receipt["next_call"] = .object(["action": .string("ability.enable"), "args": .object(["id": .string(id)])])
                    receipt["detail"] = .string("\(name) is kept and still off, as it was before its trial was set aside.")
                    return timing.timed(receipt)
                }
                if candidate.program.entry.callable, let run = Self.runCall(id, manifest) {
                    receipt["next_call"] = run
                    receipt["detail"] = .string("\(name) is kept and on: run it as authored.\(id); its first real run is its proof.")
                } else if candidate.program.entry.callable {
                    let required = JSONValue.stringArray(manifest["inputSchema"]?.objectValue?["required"])
                    if !required.isEmpty, manifest["answers"]?.objectValue?.isEmpty != false {
                        let action = manifest["face"]?.objectValue?["action"]?.stringValue ?? ToolNameAliases.authoredAction(id)
                        let args = Dictionary(uniqueKeysWithValues: Set(required).map { ($0, JSONValue.null) })
                        receipt["next_call"] = .object(["action": .string(action), "args": .object(args)])
                        receipt["detail"] = .string("\(name) is kept and on. Replace each null in next_call.args with the required input before calling \(action).")
                    } else {
                        receipt["detail"] = .string("\(name) is kept and on: \(Self.runWords(id, manifest)); its first real run is its proof.")
                    }
                } else {
                    receipt["next_call"] = .object(["action": .string("ability.read"), "args": .object(["id": .string(id)])])
                    receipt["detail"] = .string("\(name) is kept and on. It is a page, drawn by face(input), never called; it defines no run(input).")
                }
                return timing.timed(receipt)
            }
            receipt["ability_status"] = try row(id)?["status"] ?? .null
            receipt["next_call"] = .object(["action": .string("ability.validate"), "args": .object(["id": .string(id)])])
            receipt["detail"] = .string("\(name) is saved as a draft. ability.validate rehearses it; ability.enable keeps it "
                + (fullMac ? "(yours when it is your own work)." : "(below Full Mac, the user's card)."))
            return timing.timed(receipt)
        } catch {
            switch staged {
            case .none: throw error
            case .attempted, .committed:
                throw PartError.stagedButFailed(digest: candidate.digest, committed: staged == .committed, why: error.localizedDescription)
            }
        }
    }

    private func setAside(_ id: String, accounting: [String: JSONValue], why: String?, steer: [String], fullMac: Bool, origin given: JSONValue?,
        invocation: Invocation) async throws -> [String: JSONValue] {
        guard let open = accounting["trial"] else { throw PartError.saveRefusal("\(id) has no open trial to set aside. To stop it running: ability.disable {id:\"\(id)\"}.") }
        guard case .object(let trial) = open, let version = Self.string(trial, "version"), let keptKey = Self.string(trial, "kept") else {
            throw PartError.saveRefusal("\(id)'s open trial is unreadable in abilities/state.json; repair that record before setting it aside.")
        }
        guard let current = try abilities.read(id: id), abilities.identity(current) == version else {
            let waiting = try abilities.read(id: id, slot: .next).flatMap(abilities.identity) == version
            throw PartError.saveRefusal(waiting
                ? "\(id)'s trial version \(version.prefix(12)) is a waiting draft, never kept; ability.drop {id:\"\(id)\", pending:true} discards it."
                : "\(id)'s trial of \(version.prefix(12)) was superseded: the current version is neither it nor its waiting draft.")
        }
        guard let keptFile = try abilities.read(id: id, slot: .previous), abilities.versionKey(keptFile) == keptKey,
              let keptDigest = abilities.identity(keptFile) else {
            throw PartError.saveRefusal("The kept version \(keptKey) is no longer \(id)'s retained previous version, so it cannot be saved forward.")
        }
        let kept = try store.load(id: id, digest: keptDigest)
        var receipt = try await save(["id": .string(id)], steer: steer, fullMac: fullMac, origin: given, invocation: invocation,
            keptSelf: (kept, why))
        receipt["detail"] = .string("The earlier version \(keptKey) was saved forward as a new version. " + (Self.string(receipt, "detail") ?? ""))
        return receipt
    }

    func declaredActions(_ manifest: [String: JSONValue], program: OwnedProgram?) async throws -> [String] {
        let earlier = JSONValue.stringArray(manifest["declaredActions"] ?? manifest["actions"])
        guard manifest["declaredActions"] == nil, let program else { return earlier }
        let calls = try await OwnedProgramRunner(dataRoot: root).analyze(program).calls
        let derived = Set(AbilityStore.reachActions(try Self.declaredStrings(Self.fields(manifest["reach"] ?? .null)["capabilities"],
            name: "reach.capabilities")) + calls.literal.filter { $0.inferred && !$0.primitive }.map(\.id))
        return earlier.filter { !derived.contains($0) }
    }
}
