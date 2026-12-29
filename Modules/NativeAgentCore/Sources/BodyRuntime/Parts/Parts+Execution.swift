import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import CryptoKit
import MindCore
// Blueprint: | `Parts+Execution.swift` | pinned calls and pure faces (a face's compositions bound from the same masked input its code read); exact run admission |

extension Parts {
    private static let faceInputs = NativeAgentSecretRedactor.FaceInputs()

    static func revisionFailure(_ code: String, _ detail: String, id: String, version: String? = nil) -> SenseFailure {
        SenseFailure(code: code, message: detail, remedy: Repair.remedy(
            owner: "ability \(id)" + (version.map { " version \($0)" } ?? ""), nextCall: readCall(id), tap: nil,
            instruction: """
                Read \(id) and its retained versions; revise the rejected code or declaration with ability.save, then keep the reviewed version with \
                ability.enable. Do not replay observed effects.
                """))
    }

    static func revisionInspection(_ code: String, _ detail: String, id: String) -> SenseFailure {
        SenseFailure(code: code, message: detail, remedy: .object(["kind": .string("inspect"),
            "next_call": readCall(id), "instruction": .string(detail)]))
    }

    public struct CallReach: Sendable {
        public let actions: Set<String>
        public let capabilities: CapabilitySet
        public init(actions: Set<String>, capabilities: CapabilitySet) {
            self.actions = actions; self.capabilities = capabilities
        }
    }

    public func call<Value: Codable & Sendable>(id: String, input: JSONValue, requiredFingerprint: String? = nil, preview: Bool = false,
        within reach: CallReach? = nil, invocation: Invocation, as type: Value.Type = Value.self) async -> PartCallResult<Value> {
        await callValue(id: id, input: input, projection: false, pinned: requiredFingerprint, preview: preview, reach: reach,
            invocation: invocation, as: type)
    }

    @concurrent public func face(id: String, input: JSONValue, version: String, invocation: Invocation,
                                 documentRead: Bool = false) async -> PartCallResult<PartFace> {
        do {
            let prepared = try await prepareFace(id: id, input: input)
            return await face(id: id, input: prepared, version: version, invocation: invocation, documentRead: documentRead)
        } catch { return .failure(.init(code: error is CancellationError ? "cancelled" : "input_limit", message: error.localizedDescription)) }
    }

    public func prepareFace(id: String, input: JSONValue) async throws -> NativeAgentSecretRedactor.FaceInput {
        try await Self.faceInputs.prepare(id: root.standardizedFileURL.path + "\u{0}" + id, input: input)
    }

    public func face(id: String, input: NativeAgentSecretRedactor.FaceInput, version: String,
                     invocation: Invocation, documentRead: Bool = false) async -> PartCallResult<PartFace> {
        let result: PartCallResult<JSONValue> = await callValue(id: id, input: input.value, projection: true, pinned: version,
            invocation: invocation)
        switch result {
        case .failure(let error): return .failure(error)
        case .success(let value):
            do {
                return .success(try PartFace.decode(value, documentRead: documentRead)
                    .binding(reads: input.value.objectValue?["reads"].map(PartFace.Value.init)))
            }
            catch { return .failure(.init(code: "bad_face", message: error.localizedDescription)) }
        }
    }

    private func callValue<Value: Codable & Sendable>(id: String, input: JSONValue, projection: Bool,
        pinned: String? = nil, preview: Bool = false, reach: CallReach? = nil,
        invocation: Invocation, as type: Value.Type = Value.self) async -> PartCallResult<Value> {
        do {
            try Task.checkCancellation()
            if !projection {
                guard let host = invocation.host, let turn = invocation.execution.turn else {
                    throw PartCallError(code: "door_unavailable", message: "An ability needs its originating app door and turn.")
                }
                var execution = invocation.execution
                execution.wake = nil
                let selected: (id: String, version: String)
                do {
                    guard let (selectedID, fingerprint) = try callIdentity(id) else { throw Self.missing(id) }
                    guard let version = fingerprint else {
                        throw Self.revisionFailure("state_changed", "Ability \(selectedID) has no selected code fingerprint; its body did not run.",
                            id: selectedID)
                    }
                    guard pinned == nil || pinned == version else {
                        throw Self.revisionInspection("state_changed", "Ability \(selectedID) changed before receiving its pinned input. Read its current selection.",
                            id: selectedID)
                    }
                    selected = (selectedID, version)
                } catch {
                    var refusal = Self.fields(ToolHost.failure(error, effects: "none", execution: "not_run"))
                    refusal["checker"] = .string("part_selection")
                    refusal["accounting_error"] = .string(error.localizedDescription)
                    let receipt = await host.recordRefusal(.object(refusal),
                        input: ["action": .string("authored." + Self.referenceID(id)), "args": input, "preview": .bool(preview)],
                        turn: turn, surface: execution.surface)
                    return Self.callResult(receipt, as: type)
                }
                execution.valueReach = reach.map { .init(id: selected.id, actions: $0.actions, capabilities: $0.capabilities) }
                execution.valueIdentity = selected
                let receipt = await host.perform(["action": .string("authored." + selected.id), "args": input, "preview": .bool(preview)],
                    execution: execution)
                try Task.checkCancellation()
                return Self.callResult(receipt, as: type)
            }
            guard let row = try abilities.selectedPart(id)?.row, let version = Self.string(row, "codeFingerprint") else { throw Self.missing(id) }
            guard pinned == nil || pinned == version else {
                throw Self.revisionInspection("state_changed",
                    "Ability \(id) selected \(version) before projection; read its current selection.", id: id)
            }
            var invocation = invocation
            invocation.execution.wake = nil
            let receipt = try await runSelected(id: id, input: input, pinned: version,
                preview: false, replay: nil, projection: true, invocation: invocation)
            try Task.checkCancellation()
            return Self.callResult(receipt, as: type)
        } catch {
            return .failure((error as? PartCallError) ?? .init(
                code: error is CancellationError ? "cancelled" : (error as? ToolFailureError)?.code ?? (error as? SenseFailure)?.code ?? "failed",
                message: error.localizedDescription))
        }
    }

    static func callResult<Value: Codable & Sendable>(_ raw: JSONValue, as type: Value.Type) -> PartCallResult<Value> {
        let outer = Self.fields(raw)
        let receipt: [String: JSONValue]
        if outer["action"] != nil, let result = outer["result"]?.objectValue { receipt = result }
        else { receipt = outer }
        do {
            guard receipt["status"] == .string("ok"),
                  receipt["accounting_error"] == nil else {
                let terminal = Self.fields(receipt["error"] ?? receipt["stopped"] ?? .null)
                throw PartCallError(code: Self.string(receipt, "reason") ?? Self.string(terminal, "reason") ?? "failed",
                    message: Self.string(receipt, "detail") ?? Self.string(receipt, "accounting_error")
                        ?? Self.string(terminal, "message") ?? "The part did not return a complete decision.")
            }
            let value = receipt["returned"] ?? .null
            if type == JSONValue.self, let returned = value as? Value { return .success(returned) }
            return .success(try JSONDecoder().decode(type, from: value.serializedData(pretty: false)))
        } catch {
            return .failure((error as? PartCallError) ?? .init(
                code: error is CancellationError ? "cancelled" : (error as? ToolFailureError)?.code ?? (error as? SenseFailure)?.code ?? "failed",
                message: error.localizedDescription))
        }
    }

    static func runs(_ row: [String: JSONValue]) -> Bool {
        row["status"] == .string("active") && row["language"] == .string("javascript") && row["codeFingerprint"]?.stringValue != nil
            && row["callable"] == .bool(true)
    }

    public enum Arrival: Sendable { case message, stop }

    @concurrent public func run(id: String, input: JSONValue, requiredFingerprint: String? = nil, preview: Bool = false,
                    replay: OwnedProgramRunner.Replay? = nil, invocation: Invocation) async throws -> JSONValue {
        var invocation = invocation
        invocation.execution.valueIdentity = nil
        var input = input, pinned = requiredFingerprint, runs: Int64 = 0
        var before: (input: JSONValue, answer: JSONValue)?
        var calls: [JSONValue] = [], changed: [JSONValue] = [], ledgerBytes = 0
        var effects = ToolFailureError.Effects.none
        var notebookChanged: JSONValue?
        while true {
            let startedAt = Date()
            let receipt: JSONValue
            do {
                receipt = try await runSelected(id: id, input: input, pinned: pinned, preview: preview, replay: replay, invocation: invocation)
            }
            catch {
                var terminal = ToolHost.failure(error, effects: "none", execution: "not_run")
                var fields = Self.fields(terminal)
                fields["checker"] = .string("part_admission")
                if id == MindMemoryJudgment.DigestPart.id, let failure = error as? SenseFailure,
                   MindMemoryJudgment.DigestPart.helperUnavailable(failure.code) {
                    fields["reason"] = .string("digest_helper_unavailable")
                }
                terminal = .object(fields)
                if !preview, id != MindMemoryJudgment.DigestPart.id, id != DreamPart.id {
                    do {
                        if let version = try pinned ?? row(id).flatMap({ Self.string($0, "codeFingerprint") }) {
                            terminal = await abilities.settleRun(id: id, version: version, receipt: terminal, input: nil,
                                turn: invocation.execution.turn, at: startedAt)
                        }
                    } catch {
                        fields["accounting_error"] = .string(error.localizedDescription)
                        terminal = .object(fields)
                    }
                }
                receipt = terminal
            }
            runs += 1
            var result = Self.fields(receipt)
            let answer = result["returned"] ?? .null, again = Self.fields(answer)["again"] ?? .null
            let carrying = !preview && replay == nil && result["status"] == .string("ok") && result["accounting_error"] == nil && again != .null
            guard carrying || runs > 1 else { return receipt }
            if case .array(let rows)? = result["calls"] {
                calls += rows.map { var row = Self.fields($0); row["run"] = .int(runs); return .object(row) }
                do { ledgerBytes += try JSONValue.array(rows).serializedData(pretty: false).count }
                catch {
                    throw ToolFailureError("""
                        Ability \(id)'s completed run returned a call ledger that could not be encoded: \(error.localizedDescription). The run already \
                        happened; no continuation was started. Inspect its reached actions before repeating the ability.
                        """,
                        effects: .unknown, owner: "authored.\(id)", code: "call_ledger_encoding_failed",
                        instruction: """
                            Inspect the completed run and its reached actions before repeating any change; repair the value that the ledger could not \
                            encode.
                            """, recovery: .reconcile)
                }
            }
            if case .array(let rows)? = result["changed"] {
                changed += rows.map { if case .string(let call) = $0 { .string("run \(runs) " + call) } else { $0 } }
            }
            let lastEffects = OwnedProgramRunner.reportedEffect(result["effects"]) ?? .unknown
            effects = effects.merging(lastEffects)
            if let reported = result["notebook_changed"], notebookChanged != .null,
               notebookChanged != .bool(true) || reported == .null {
                notebookChanged = reported
            }
            if runs > 1 {
                result["ran_on"] = input
                result["calls"] = .array(calls)
                result["changed"] = changed.isEmpty ? nil : .array(changed)
                result["effects"] = .string(effects.rawValue)
                result["notebook_changed"] = notebookChanged
                result["execution"] = .string(result["status"] == .string("ok") ? "executed" : "attempted")
                if result["status"] != .string("ok"), lastEffects == .none, effects != .none {
                    let notebook = switch notebookChanged {
                    case .bool(true): "An earlier invocation changed the ability's notebook. "
                    case .null: "An earlier notebook write has an unconfirmed result. "
                    default: ""
                    }
                    result["remedy"] = Repair.reconcile(instruction: notebook
                        + "Inspect the earlier invocations' effects before continuing. Preserve completed writes and do only what remains.",
                        nextCall: Self.readCall(id))
                    result["try_instead"] = nil
                    result["next_call"] = nil
                }
            }
            result["runs"] = .int(runs)
            guard carrying else { return .object(result) }
            if result["handed_back"] != nil { return .object(result) }
            let goOn = "call it again with again as its input to go on."
            let handBack: String? = if before.map({ $0.input == input && $0.answer == answer }) == true {
                "Its last run had the same input and answer as the one before, so it made no progress and handed back; " + goOn
            } else if ledgerBytes >= OwnedProgramRunner.ledgerLimit {
                "Its runs' receipt ledger reached 4 MiB, so it handed back; " + goOn
            } else if let arrived = invocation.arrived {
                switch arrived() {
                case .message?: "A message arrived for you while it worked, so it handed back; " + goOn
                case .stop?: "The turn stopped while it worked, so it handed back; " + goOn
                case nil: nil
                }
            } else { "It goes on by itself only in a conversation turn, so it handed back; " + goOn }
            if let handBack { result["handed_back"] = .string(handBack) }
            if handBack != nil || Task.isCancelled { return .object(result) }
            invocation.progressed?()
            before = (input, answer); input = again; pinned = Self.string(result, "version")
        }
    }

    @concurrent private func runSelected(id: String, input: JSONValue, pinned: String?, preview: Bool, replay: OwnedProgramRunner.Replay?,
        projection: Bool = false, invocation: Invocation) async throws -> JSONValue {
        var invocation = invocation
        let encoded = OwnedProgramRunner.Input(input)
        if !projection {
            guard case .object = input, try encoded.bytes.get().count <= 4 * 1024 * 1024 else {
                throw SenseFailure(code: "input_limit", message: "part.call input is a JSON object of at most 4 MiB.", remedy: .object([
                    "kind": .string("correct_arguments"), "instruction": .string("Pass a JSON object of at most 4 MiB; read the ability's params."),
                    "next_call": Self.readCall(id)]))
            }
            if let path = NativeAgentSecretRedactor.secretPath(input) {
                throw SenseFailure(code: "secret_in_input", message: "\(path) carries a credential; credentials never enter a part.", remedy: .object([
                    "kind": .string("correct_arguments"), "instruction": .string("Remove credentials from the part's input; use its gated actions.")]))
            }
        }
        guard let host = invocation.host else { throw PartError.invalid("An ability needs the gated app door of a conversation or wake run.") }
        guard let part = try abilities.selectedPartSnapshot(id) else { throw Self.missing(id) }
        let row = part.row
        guard row["status"] == .string("active") else {
            guard let status = Self.string(row, "status"), status != "unavailable" else {
                throw Self.revisionFailure("not_active", Self.string(row, "unavailableReason") ?? "Ability \(id) is unavailable.", id: id)
            }
            throw Self.revisionInspection("not_active", """
                \(id) is \(status); read it before requesting ability.enable for its exact version. A user's off-switch \
                remains the user's decision.
                """, id: id)
        }
        guard let digest = Self.string(row, "codeFingerprint") else {
            throw Self.revisionFailure("state_changed", "Active ability \(id) has no selected code fingerprint.", id: id, version: pinned)
        }
        guard pinned == nil || pinned == digest else {
            throw Self.revisionInspection("state_changed", "Ability \(id) selected a different version. Read its current selection.", id: id)
        }
        let selection: OwnedProgramStore.Selection
        do {
            guard part.file != nil else { throw Self.missing(id) }
            selection = try part.decodeCandidate(using: store)
            guard selection.candidate.digest == digest else {
                throw SenseFailure(code: "integrity", message: "The current file no longer selects the requested digest.")
            }
        }
        catch { throw Self.revisionFailure("integrity", "Ability \(id) version \(digest) is unreadable: \(error.localizedDescription)", id: id,
            version: digest) }
        let candidate = selection.candidate
        if let reach = invocation.execution.valueReach, reach.id == id {
            guard Set(candidate.program.dependencies).isSubset(of: reach.actions),
                  candidate.program.permissions.allSatisfy(reach.capabilities.contains(wireName:)) else {
                throw SenseFailure(code: "caller_reach",
                    message: "The selected part exceeds this caller's action or capability reach; the part did not run.",
                    remedy: .object(["kind": .string("correct_arguments"), "next_call": Self.readCall(id),
                        "instruction": .string("Choose a part whose declared actions and capabilities fit this caller's reach.")]))
            }
        }
        invocation.execution.valueReach = nil
        let dependencyRev: [String]
        if let scriptHost = host as? AppScriptRunner.Host {
            dependencyRev = try scriptHost.dependencyRevision(snapshot: part)
        } else {
            dependencyRev = try host.dependencyRevision()
        }
        let revision = part.revision + dependencyRev
        try await checkAdmission(selection, row: row)
        let dependencySnapshot = try await checkDependencies(candidate, invocation: invocation)
        if !projection, invocation.execution.wake == nil, let problem = input.schemaProblem(schema: candidate.program.schema) {
            throw SenseFailure(code: "bad_input", message: "Its input: \(problem.words).", remedy: .object([
                "kind": .string("correct_arguments"), "instruction": .string(
                    "Correct the input to match \(problem.expected); ability.read shows \(id)'s params."),
                "next_call": Self.readCall(id)]))
        }
        if preview {
            invocation.execution.turn?.doorPreview = .program(id)
            invocation.execution.preview = true
        }
        let admittedInvocation = invocation
        let perform: @Sendable () async throws -> JSONValue = {
            try await self.runAdmitted(candidate, input: encoded, revision: revision, dependencySnapshot: dependencySnapshot,
                preview: preview, replay: replay, projection: projection, host: host, invocation: admittedInvocation)
        }
        if !projection {
            guard let result = await host.admitTool(id, input: Self.fields(input), execution: invocation.execution, effect: perform) else {
                throw SenseFailure(code: "door_unavailable", message: "The ability's gate returned no execution receipt.")
            }
            return result
        }
        return try await perform()
    }

    private func runAdmitted(_ candidate: OwnedProgramStore.Candidate, input encoded: OwnedProgramRunner.Input,
        revision: [String], dependencySnapshot selectedSnapshot: JSONValue,
        preview: Bool, replay: OwnedProgramRunner.Replay?, projection: Bool, host: any OwnedProgramToolHost,
        invocation: Invocation) async throws -> JSONValue {
        let id = candidate.id, digest = candidate.digest
        let judgment = id == MindMemoryJudgment.DigestPart.id && !projection
            ? invocation.execution.turn?[MindMemoryJudgment.DigestPart.Key.self] : nil
        let dream = id == DreamPart.id && !projection ? invocation.execution.turn?[DreamPart.Key.self] : nil
        let fieldRepair = id == FieldRepairPart.id && !projection ? invocation.execution.turn?[FieldRepairPart.Key.self] : nil
        let startedAt = Date()
        let dependencySnapshot = if projection { selectedSnapshot } else {
            try await checkSelected(candidate, pinned: digest, invocation: invocation)
        }
        if id == MindMemoryJudgment.DigestPart.id, !projection, judgment == nil {
            throw SenseFailure(code: "digest_needs_moment", message: "The turn digest runs on a recorded moment through after-turn interpretation.")
        }
        if id == DreamPart.id, !projection {
            guard let dream, encoded.value == dream.input, !preview, replay == nil, !candidate.program.isResident else {
                throw SenseFailure(code: "dream_needs_night", message: "The dream cycle runs once on the dream or REM owner's captured evidence.")
            }
        }
        if id == FieldRepairPart.id, !projection {
            guard let fieldRepair, encoded.value == fieldRepair.input, !preview, replay == nil, !candidate.program.isResident else {
                throw SenseFailure(code: "field_repair_needs_reading", message: "Field repair needs the organism owner's captured reading.")
            }
        }
        let binding = OwnedProgramRunner.Binding(revision: revision)
        var selected: OwnedProgram
        if projection {
            guard Self.fields(Self.fields(candidate.manifest)["face"] ?? .null)["projection"] == .bool(true) else {
                throw SenseFailure(code: "no_face", message: "This part does not declare face.projection.")
            }
            let owned = candidate.owned
            selected = OwnedProgram(kind: owned.kind, id: id, version: owned.version, source: owned.source, entry: .face,
                dependencies: owned.dependencies, permissions: owned.permissions, seconds: owned.seconds)
        } else {
            guard candidate.program.entry.callable else {
                throw SenseFailure(code: "page_not_call", message: """
                    \(id) is a page, drawn by face(input); it defines no run(input), so it is never called. Read it with ability.read, or add run(input) \
                    with ability.save to make it callable.
                    """)
            }
            selected = candidate.owned
        }
        selected.analysis = try await OwnedProgramRunner(dataRoot: root).analyze(candidate.program)
        let program = selected
        let dataRoot = root
        let readPaths = JSONValue.stringArray(Self.fields(Self.fields(candidate.manifest)["reach"] ?? .null)["readPaths"] ?? .array([]))
        let grants = try PartReachGrant.parse(program.permissions)
        let broker = program.isResident && !preview
            ? try await OwnedProgramRunner.holding(program, dataRoot: dataRoot,
                make: { ToolPrimitiveBroker(permissions: grants, abilityID: id, dataRoot: dataRoot,
                    readPaths: readPaths, held: AbilityStore(dataRoot: dataRoot)) },
                end: { _ = await $0.close() })
            : ToolPrimitiveBroker(permissions: grants, abilityID: id, dataRoot: dataRoot, readPaths: readPaths)
        let profile = ToolHost(base: host, candidate: candidate, broker: broker, streamRun: .init(wake: invocation.execution.wake),
            dataRoot: root, openScreenWatch: invocation.openScreenWatch,
            projection: projection, preview: preview,
            readOnly: invocation.execution.turn?[ToolHost.ChildRead.self] == true || ToolHost.readOnly(candidate, input: encoded.value),
            admission: {
                try await binding.check(self.abilities.revision() + host.dependencyRevision()) {
                    _ = try await self.checkSelected(candidate, pinned: digest, invocation: invocation)
                }
            })
        await broker.begin()
        var execution = invocation.execution
        if !projection, !preview, judgment == nil, dream == nil, fieldRepair == nil {
            execution.capture = OwnedProgramRunner.Capture(isWake: execution.wake != nil)
        }
        execution.dependencySnapshot = projection ? nil : (id: id, version: digest, shapes: dependencySnapshot)
        let (reply, input) = await withTaskCancellationHandler {
            await OwnedProgramRunner(dataRoot: root).run(program, admitted: encoded, preview: preview, replay: replay, host: profile, execution: execution)
        } onCancel: { broker.cancelStreams(profile.streamRun) }
        var result = Self.fields(reply)
        let watched = await settle { await broker.finish(run: profile.streamRun) }
        if !watched.isEmpty { result["watch"] = watched.count == 1 ? watched[0] : .array(watched) }
        result["ability"] = .string(id); result["version"] = .string(candidate.digest)
        if judgment == nil, dream == nil, result["status"] == .string("ok"), let returned = result["returned"]?.objectValue,
           returned["status"] == .string("refused") {
            result["status"] = .string("refused")
            for key in ["reason", "reasons", "gate_reason", "not_run_status", "detail", "message", "checker", "remedy"] {
                result[key] = returned[key]
            }
        }
        if result["status"] == .string("stopped"), !program.isStrict {
            let stopped = Self.fields(result["stopped"] ?? .null)
            result["status"] = .string(stopped["not_run_status"] == .string("approval_filed") ? "waiting_approval"
                : stopped["reason"] == .string("cancelled") ? "cancelled" : "refused")
            result["reason"] = stopped["reason"]; result["detail"] = stopped["detail"]
            for key in ["approvalId", "not_run_status", "remedy"] { result[key] = stopped[key] }
        }
        if result["status"] != .string("ok"), result["detail"] == nil {
            let terminal = Self.fields(result["stopped"] ?? result["error"] ?? .null)
            let rows: [JSONValue] = if case .array(let rows)? = result["calls"] { rows } else { [] }
            let named = terminal["n"].flatMap { n in rows.first { Self.fields($0)["n"] == n } }.flatMap { Self.string(Self.fields($0), "detail") }
            if let words = [named, Self.string(terminal, "message"), Self.string(terminal, "detail")].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                result["detail"] = .string(words)
            }
        }
        if projection, !preview, replay == nil, result["status"] == .string("ok"), candidate.manifest.objectValue?["why"] != nil {
            do { try await settle { try self.abilities.firstFace(id: id, version: digest, at: startedAt) } }
            catch { nativeLog("[ability] First face return unconfirmed for %@ at %@: %@", id, digest, TurnSecretRedactor.redactText(error.localizedDescription)) }
        }
        if !projection, !preview {
            if let dream {
                return await settleDream(dream, result: result, version: digest, turn: invocation.execution.turn, at: startedAt)
            }
            if let judgment {
                return await settleDigest(judgment, result: result, id: id, version: digest, turn: invocation.execution.turn, at: startedAt)
            }
            if let fieldRepair {
                let answer = result.removeValue(forKey: "returned") ?? .null
                _ = OwnedProgramRunner.journal(result.removeValue(forKey: "journal_ref"))
                let plan = result["status"] == .string("ok") ? (try? fieldRepair.reading.verify(answer)) : nil
                if result["status"] == .string("ok"), plan == nil {
                    result["status"] = .string("error")
                    result["reason"] = .string("bad_field_repair")
                    result["detail"] = .string("The field repair returned an invalid plan for its captured evidence.")
                    result["error"] = .object(["reason": .string("validation_failed")])
                }
                let receipt = await abilities.settleRun(id: id, version: digest, receipt: .object(result),
                    input: nil, turn: invocation.execution.turn, at: startedAt)
                if let plan, receipt.objectValue?["accounting_error"] == nil { await fieldRepair.keep(plan) }
                return receipt
            }
            if result["status"] != .string("ok"), result["checker"] == nil { result["checker"] = .string("part") }
            return await abilities.settleRun(id: id, version: digest, receipt: .object(result), input: replay == nil ? input : nil,
                dependencySnapshot: dependencySnapshot, turn: invocation.execution.turn, at: startedAt, history: execution.capture?.data)
        }
        return .object(result)
    }

    private func settleDream(_ dream: DreamPart, result: [String: JSONValue], version: String, turn: Turn?, at: Date) async -> JSONValue {
        await settle {
            var result = result
            let returned = result.removeValue(forKey: "returned") ?? .null
            _ = OwnedProgramRunner.journal(result.removeValue(forKey: "journal_ref"))
            var verified: DreamPart.Reading?
            let cancelled = result["stopped"]?.objectValue?["reason"] == .string("cancelled")
            if !cancelled, await dream.rejectedModelResult {
                result["status"] = .string("error")
                result["reason"] = .string("bad_dream_policy")
                result["error"] = .object(["reason": .string("validation_failed")])
            } else if result["status"] == .string("ok") {
                do { verified = try await dream.verify(returned) }
                catch {
                    result["status"] = .string("error")
                    result["reason"] = .string("bad_dream_policy")
                    result["detail"] = .string(DreamPart.redact(error.localizedDescription))
                    result["error"] = .object(["reason": .string("validation_failed")])
                }
            }
            if result["status"] != .string("ok"), result["checker"] == nil { result["checker"] = .string("part") }
            let receipt = if dream.preview { JSONValue.object(result) }
                else { await abilities.settleRun(id: DreamPart.id, version: version, receipt: .object(result), input: nil, turn: turn, at: at) }
            if let verified, receipt.objectValue?["accounting_error"] == nil { await dream.keep(verified) }
            return receipt
        }
    }

    private func settleDigest(_ digest: MindMemoryJudgment.DigestPart, result: [String: JSONValue], id: String, version: String,
                              turn: Turn?, at: Date) async -> JSONValue {
        await settle {
            var result = result
            let terminal = Self.fields(result["error"] ?? .null)
            if terminal["origin"] == .string("runtime"), let reason = Self.string(terminal, "reason"),
               MindMemoryJudgment.DigestPart.helperUnavailable(reason) {
                result["reason"] = .string("digest_helper_unavailable")
                return .object(result)
            }
            let returned = result.removeValue(forKey: "returned") ?? .null
            var verified: AfterTurnInterpretation?
            if let failure = await digest.modelFailure {
                let code: String
                switch failure.interpretationFailure {
                case .envelope, .caring, .affect, .memories, .cares:
                    code = "validation_failed"
                    result["remedy"] = Self.revisionInspection("validation_failed",
                        "The Memory answer did not pass validation. Read the selected digest and the reported validation detail.", id: id).remedy
                case .cancellation:
                    code = "cancelled"
                default: code = "digest_model_unavailable"
                }
                result["status"] = .string("failed")
                result["reason"] = .string(code)
                result["detail"] = .string(failure.localizedDescription)
                result["error"] = .object(["reason": .string(code)])
                if code == "digest_model_unavailable" { return .object(result) }
            } else if result["status"] == .string("ok") {
                do {
                    let judgment = try await digest.verify(returned)
                    verified = judgment
                    if judgment.rejections?.isEmpty == false {
                        result["status"] = .string("partial")
                        result["reason"] = .string("digest_parts_owed")
                        result["detail"] = .string("Some after-turn judgments remain owed.")
                    }
                } catch {
                    result["status"] = .string("error")
                    result["reason"] = .string("bad_digest_policy")
                    result["detail"] = .string(error.localizedDescription)
                    result["error"] = .object(["reason": .string("validation_failed")])
                }
            }
            if result["status"] != .string("ok"), result["checker"] == nil { result["checker"] = .string("part") }
            let receipt = await abilities.settleRun(id: id, version: version, receipt: .object(result), input: nil,
                turn: turn, at: at)
            if receipt.objectValue?["accounting_error"] == nil, let verified {
                await digest.keep(verified)
            }
            return receipt
        }
    }

    @discardableResult
    func checkSelected(_ candidate: OwnedProgramStore.Candidate, pinned: String, invocation: Invocation) async throws -> JSONValue {
        let selected = try abilities.selectedPartSnapshot(candidate.id)
        if let row = selected?.row, row["status"] == .string("unavailable") {
            throw Self.revisionFailure("integrity", Self.string(row, "unavailableReason") ?? "Ability \(candidate.id) is unavailable.",
                id: candidate.id, version: pinned)
        }
        guard let part = selected, part.row["status"] == .string("active"),
              part.row["codeFingerprint"] == .string(pinned) else {
            throw Self.revisionInspection("state_changed",
                "Ability \(candidate.id) version \(pinned) was stopped or replaced; read its current selection.", id: candidate.id)
        }
        guard part.file != nil else {
            throw Self.revisionFailure("integrity", "Ability \(candidate.id) version \(pinned) has no selected file.", id: candidate.id, version: pinned)
        }
        try await checkAdmission(candidate, part: part)
        return try await checkDependencies(candidate, invocation: invocation)
    }

    public func checkAdmission(_ candidate: OwnedProgramStore.Candidate) async throws {
        guard let part = try abilities.selectedPartSnapshot(candidate.id), part.file != nil else { throw Self.missing(candidate.id) }
        try await checkAdmission(candidate, part: part)
    }

    private func checkAdmission(_ candidate: OwnedProgramStore.Candidate, part: AbilityStore.SelectedPart) async throws {
        let selection = try part.decodeCandidate(using: store)
        guard selection.candidate == candidate else {
            throw Self.revisionFailure("integrity", "Ability \(candidate.id) no longer selects its admitted candidate.", id: candidate.id,
                version: candidate.digest)
        }
        try await checkAdmission(selection, row: part.row)
    }

    private func checkAdmission(_ selection: OwnedProgramStore.Selection, row: [String: JSONValue]) async throws {
        let candidate = selection.candidate
        guard row["codeFingerprint"] == .string(candidate.digest), row["inputSchema"] == candidate.program.schema,
              row["actions"] == .array(candidate.program.dependencies.map(JSONValue.string)),
              row["activePath"] == .string(selection.path.path),
              case .object(let admission)? = row["admission"] else {
            throw Self.revisionFailure("integrity",
                "Ability \(candidate.id) version \(candidate.digest) no longer matches its admission or selected record.", id: candidate.id,
                    version: candidate.digest)
        }
        let signer = ManifestSigner(dataRoot: root)
        let (errors, key) = try await signer.verification(admission)
        guard errors.isEmpty, let key, admission["candidate"] == .string(candidate.digest) else {
            throw Self.revisionFailure("integrity", "Ability \(candidate.id) version \(candidate.digest): " + (errors.isEmpty
                ? "the admission names another version." : errors.joined(separator: "; ")), id: candidate.id, version: candidate.digest)
        }
        guard admission["proof"] == (try store.proof(selection, key: key)) else {
            throw Self.revisionFailure("integrity", "Ability \(candidate.id) version \(candidate.digest) no longer matches its admitted proof.",
                id: candidate.id, version: candidate.digest)
        }
    }

    func dependencyShapes(_ actions: [String], invocation: Invocation) throws -> JSONValue {
        var shapes: [String: JSONValue] = [:]
        let host = invocation.host?.viewed()
        for action in actions {
            guard let shape = try host?.dependencyShape(action) else {
                throw ToolFailureError("Dependency \(action) is unavailable in this app door.", argumentPath: "actions", accepted: "current app action ids",
                    effects: .none,
                    nextCall: ToolFailureError.call("app", ["find": .string(action)]), code: "unknown_dependency", status: .refused,
                    instruction: "Find the current action, then correct this ability's call or actions declaration with ability.save.", recovery:
                        .correctArguments)
            }
            shapes[action] = shape
        }
        return .object(shapes)
    }

    func staleCalls(_ calls: OwnedProgram.Calls, of candidate: OwnedProgramStore.Candidate, host: any OwnedProgramToolHost) throws
        -> [(call: OwnedProgram.Calls.Literal, problem: String, index: Int)] {
        let primitives = ToolHost.primitives
        return try calls.literal.enumerated().compactMap { index, call in
            guard !(call.primitive && primitives.contains(call.spelling)), let given = call.given,
                  let problem = try host.callProblem(call.id, given: given,
                      schema: call.id == "authored." + candidate.id ? candidate.program.schema : nil) else { return nil }
            return (call, problem, index)
        }
    }

    func dependencyDoor(_ candidate: OwnedProgramStore.Candidate, invocation: Invocation) throws -> any OwnedProgramToolHost {
        let door = invocation.host?.viewed()
        if let action = Self.string(Self.fields(Self.fields(candidate.manifest)["face"] ?? .null), "action"),
           let owner = try door?.action(action), owner.partID != candidate.id {
            throw Self.revisionFailure("face_action_collision", """
                Ability \(candidate.id) cannot own face.action \(action); it belongs to \(owner.partID ?? "the app"). Remove it or choose an unused \
                action id.
                """, id: candidate.id, version: candidate.digest)
        }
        guard let host = door else {
            throw SenseFailure(code: "door_unavailable",
                message: "This run has no gated app door, so its app-action dependencies could not be checked. Use the app door of a conversation or wake run.")
        }
        return host
    }

    @discardableResult
    public func checkDependencies(_ candidate: OwnedProgramStore.Candidate, invocation: Invocation) async throws -> JSONValue {
        let host = try dependencyDoor(candidate, invocation: invocation)
        let analysis = try await OwnedProgramRunner(dataRoot: root).analyze(candidate.program.source)
        if let (call, problem, _) = try staleCalls(analysis.calls, of: candidate, host: host).first {
            let given = call.given
            let file = try AbilityStore.File(id: candidate.id, kind: .part, metadata: ["record": candidate.manifest], body: candidate.program.source,
                pathExtension: "js")
            let next = try JSONValue.parse(Data(abilities.repairCall(file).utf8))
            throw SenseFailure(code: "stale_dependency",
                message: "Call \(call.id) at line \(call.line): \(problem). Revise \(candidate.id) with ability.save, then keep the reviewed version.",
                remedy: .object(["kind": .string("correct_arguments"),
                    "owner": .string("ability \(candidate.id) version \(candidate.digest) > line \(call.line) > \(problem)"),
                    "next_call": next, "try_instead": try await host.callAdvice(call.id, given: given),
                    "instruction": .string("Correct the named call and field, then keep the reviewed version. Do not replay observed effects.")]))
        }
        if let problem = try AppActions.unreadWords(in: analysis, dataRoot: root, turn: invocation.execution.turn) {
            throw SenseFailure(code: "answer_field_unknown", message: "\(candidate.id): \(problem) Nothing ran.", remedy: .object([
                "kind": .string("correct_arguments"), "next_call": Self.readCall(candidate.id),
                "instruction": .string("Read the field the action returns: ability.save {id, edits:[{old, new}]} puts the line right, then run it again.")]))
        }
        var shapes: [String: JSONValue] = [:]
        for action in candidate.program.dependencies { shapes[action] = try host.dependencyShape(action) ?? .null }
        return .object(shapes)
    }
}
