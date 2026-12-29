import Dispatch
import Synchronization
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OwnedProgramRunner.swift` | Authored program analysis, execution and resident lease use |

public struct OwnedProgramRunner: OwnedProgramRunning {
    public static let sourceLimit = AbilityStore.sourceLimit
    public static let ledgerLimit = 4 * 1024 * 1024
    public static let logLimit = 2 * 1024
    public static let inputLimit = 16 * 1024
    public actor Binding {
        private var revision: [String]
        private var checked: Task<Void, Error>?
        private var generation = UUID()
        public init(revision: [String]) { self.revision = revision }
        deinit { checked?.cancel() }
        public func check(_ revision: [String], refresh: @escaping @Sendable () async throws -> Void) async throws {
            try Task.checkCancellation()
            if self.revision != revision {
                checked?.cancel()
                self.revision = revision
                generation = UUID()
                checked = Task {
                    try Task.checkCancellation()
                    try await refresh()
                    try Task.checkCancellation()
                }
            }
            let generation = self.generation
            if let checked {
                try await withTaskCancellationHandler { try await checked.value } onCancel: { checked.cancel() }
            }
            try Task.checkCancellation()
            guard self.generation == generation else { throw CancellationError() }
        }
    }
    public typealias SandboxProfile = @Sendable (URL) throws -> String
    let helperURL: URL
    let dataRoot: URL
    let sandboxProfile: SandboxProfile
    static let residents = Residents()
    private final class CachedAnalysis: NSObject {
        let value: OwnedProgram.Analysis
        init(_ value: OwnedProgram.Analysis) { self.value = value }
    }
    private static let analyses: Mutex<NSCache<NSString, CachedAnalysis>> = {
        let values = NSCache<NSString, CachedAnalysis>()
        values.totalCostLimit = 16 * 1024 * 1024
        return Mutex(values)
    }()
    static let helpers = HelperSupervisor()
    private(set) var profileIdentity: UUID?
    public init(helperURL: URL = SenseHostLocator.helperURL, dataRoot: URL, sandboxProfile: @escaping SandboxProfile) {
        self.profileIdentity = UUID()
        self.helperURL = helperURL; self.dataRoot = dataRoot; self.sandboxProfile = sandboxProfile
    }
    public init(dataRoot: URL) {
        let helper = SenseHostLocator.helperURL
        self.init(helperURL: helper, dataRoot: dataRoot) { scratch in
            try SenseSandboxProfile.build(reach: SenseReach(), helperURL: helper, scratch: scratch,
                dataRoot: dataRoot, personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot))
        }
        profileIdentity = nil
    }
    public func analyze(_ program: OwnedProgram) async throws -> OwnedProgram.Analysis {
        if let analysis = program.analysis { return analysis }
        return try await analyze(program.source)
    }
    @concurrent public func analyze(_ source: String) async throws -> OwnedProgram.Analysis {
        guard source.utf8.count <= Self.sourceLimit else {
            throw SenseFailure(code: "input_limit", message: "Program source exceeds \(Self.sourceLimit) bytes.")
        }
        try Task.checkCancellation()
        let digest = SHA256Hex.of(utf8: source)
        if let cached = Self.analyses.withLock({ $0.object(forKey: digest as NSString)?.value }) { return cached }
        let parser = OwnedProgramRunner(dataRoot: dataRoot)
        let process = try Self.helpers.analyzer(parser)
        defer { Self.helpers.recycle(.analyzer(process), for: parser) }
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                process.begin(id: 1, seconds: nil)
                try process.send(.object(["id": .int(1), "type": .string("analyze"), "source": .string(source)]))
                for await event in process.events {
                    try Task.checkCancellation()
                    switch event {
                    case .ended(let detail): throw process.failure ?? SenseFailure(code: "crashed", message: detail)
                    case .frame(let frame):
                        guard frame.flags == 0, case .object(let fields) = try JSONValue.parse(frame.header), fields["id"] == .int(1) else {
                            throw SenseFailure(code: "bad_output", message: "Invalid analyzer reply.")
                        }
                        if fields["type"] == .string("failed"), let failure = fields["failure"] {
                            throw try JSONDecoder().decode(SenseFailure.self, from: JSONEncoder().encode(failure))
                        }
                        guard fields["type"] == .string("analysis"), let json = fields["facts"]?.stringValue else {
                            throw SenseFailure(code: "bad_output", message: "Expected exact-source analysis.")
                        }
                        try process.claimCompletion(1)
                        let analysis = try OwnedProgram.Analysis(data: Data(json.utf8), source: source)
                        Self.analyses.withLock { $0.setObject(CachedAnalysis(analysis), forKey: digest as NSString, cost: json.utf8.count + source.utf8.count) }
                        return analysis
                    }
                }
                try Task.checkCancellation()
                throw process.failure ?? SenseFailure(code: "crashed", message: "Sense helper closed before returning its analysis.")
            } onCancel: { process.stop() }
        } catch {
            process.stop()
            throw error
        }
    }
    package struct Input: Sendable {
        package let value: JSONValue
        let supplied: JSONValue
        package let bytes: Result<Data, Error>

        package init(_ supplied: JSONValue, wake: JSONValue? = nil) {
            self.supplied = supplied
            var value = supplied
            if let wake {
                var fields = supplied.objectValue ?? [:]
                fields["wake"] = wake
                value = .object(fields)
            }
            self.value = value
            bytes = Result { try value.serializedData(pretty: false) }
        }

        fileprivate enum Source: Sendable {
            case supplied(JSONValue?)
            case admitted(Input)

            func prepare(_ program: OwnedProgram, _ execution: OwnedProgramExecution) -> Input? {
                let wake = program.isPart ? execution.wake : nil
                switch self {
                case .supplied(let value):
                    guard value != nil || wake != nil else { return nil }
                    return Input(value ?? .object([:]), wake: wake)
                case .admitted(let input):
                    return wake == nil ? input : Input(input.value, wake: wake)
                }
            }
        }
    }

    public func run(_ program: OwnedProgram, input: JSONValue? = nil, preview: Bool = false,
                    replay: Replay? = nil, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> JSONValue {
        await run(.request(program), input: .supplied(input), preview: preview, replay: replay, host: host, execution: execution).receipt
    }
    fileprivate enum Target: Sendable {
        case request(OwnedProgram)
        case held(Held)

        var program: OwnedProgram {
            switch self {
            case .request(let program): program
            case .held(let held): held.channel.program
            }
        }
    }
    private func prepared(_ selected: OwnedProgram) async throws -> OwnedProgram {
        var program = selected
        if program.isPart && program.analysis == nil { program.analysis = try await analyze(program.source) }
        return program
    }
    public func rehearsal() -> any OwnedProgramRunning { Rehearsal(runner: self) }
    private actor Rehearsal: OwnedProgramRunning {
        let runner: OwnedProgramRunner
        private var bound: (program: OwnedProgram, held: Held)?
        init(runner: OwnedProgramRunner) { self.runner = runner }
        func run(_ program: OwnedProgram, input: JSONValue?, preview: Bool,
                 replay: Replay?, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> JSONValue {
            do {
                try Task.checkCancellation()
                let held: Held
                if let bound, bound.program == program, bound.held.channel.process.isRunning {
                    held = bound.held
                } else {
                    bound = nil
                    guard replay == nil || replay?.comparing == true else {
                        throw SenseFailure(code: "crashed", message: "The fixture lost its rehearsal helper before replay.")
                    }
                    let selected = try await runner.prepared(program)
                    held = try Held(runner, channel: Channel(runner, program: selected))
                    bound = (program, held)
                }
                return await runner.run(.held(held), input: .supplied(input), preview: preview, replay: replay, host: host, execution: execution).receipt
            } catch {
                let failure = error as? SenseFailure
                return .object(["status": .string("failed"), "effects": .string("none"), "error": .object([
                    "reason": .string(error is CancellationError ? "cancelled" : failure?.code ?? "helper_unavailable"),
                    "detail": .string(error.localizedDescription)])])
            }
        }
    }
    public static func turnedAway(_ receipt: JSONValue) -> Bool {
        guard case .object(let fields) = receipt, case .object(let error)? = fields["error"] else { return false }
        return error["reason"] == .string("busy") && error["origin"] == .string("runtime")
    }
    package func run(_ program: OwnedProgram, admitted: Input, preview: Bool, replay: Replay?,
                     host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> (receipt: JSONValue, input: Input?) {
        await run(.request(program), input: .admitted(admitted), preview: preview, replay: replay, host: host, execution: execution)
    }

    @concurrent fileprivate func run(_ target: Target, input source: Input.Source, preview: Bool, replay: Replay?,
                                     host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> (receipt: JSONValue, input: Input?) {
        let program = target.program
        let input = source.prepare(program, execution)
        var execution = execution
        let woke = execution.wake != nil && program.isPart
        if woke { execution.wake = nil }
        let startedAt = Date()
        var receipt = await execute(target, input: input, preview: preview, replay: replay, host: host, execution: execution)
        if woke, replay == nil, Self.turnedAway(receipt) {
            Self.residents.turnAway(AbilityStore(dataRoot: dataRoot).root.appendingPathComponent(program.id).path)
        }
        if replay?.comparing != true, !preview, !program.isPart, program.kind != .script, program.entry != .face, !(host is OwnedProgramFixtures) {
            let observed = execution.dependencySnapshot
            receipt = await AbilityStore(dataRoot: dataRoot).settleRun(id: program.id, version: program.version,
                receipt: receipt, input: replay == nil ? input : nil,
                dependencySnapshot: observed?.id == program.id && observed?.version == program.version ? observed?.shapes : nil,
                turn: execution.turn, at: startedAt)
        }
        return (receipt, input)
    }
    private func execute(_ target: Target, input: Input?, preview: Bool,
                         replay: Replay?, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> JSONValue {
        let actions = ActionTasks()
        let receipt = await executeEffect(target, input: input, preview: preview, replay: replay, host: host, execution: execution,
            actions: actions)
        await settle { await actions.finish() }
        return receipt
    }
    private func executeEffect(_ target: Target, input: Input?, preview: Bool,
                               replay: Replay?, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution,
                               actions: ActionTasks) async -> JSONValue {
        let selected = target.program
        let execution: OwnedProgramExecution = {
            var held = execution
            held.input = input?.value; held.preview = preview
            if var turn = held.turn {
                turn.partID = selected.id; turn.abilityID = selected.isPart ? selected.id : nil
                held.turn = turn
            }
            return held
        }()
        let journal = Journal(source: selected.source, preview: preview, program: selected,
                              replay: replay, host: host, execution: execution, actionsInFlight: actions, notebookRoot: dataRoot, partID: selected.id)
        do {
            let payload: Data?
            if let input {
                guard case .object = input.value, case let bytes = try input.bytes.get(), bytes.count <= selected.inputLimit else {
                    throw SenseFailure(code: "invalid_input", message: "A program's input must be a JSON object of at most \(selected.inputLimit) bytes.")
                }
                payload = bytes
            } else { payload = nil }
            try Task.checkCancellation()
            let lease: Held
            switch target {
            case .held(let held): lease = held
            case .request:
                let program = try await prepared(selected)
                journal.strict = program.isStrict
                lease = try await hold(program, live: !preview && !(host is OwnedProgramFixtures), replay: replay != nil)
            }
            defer { withExtendedLifetime(lease) {} }
            let channel = lease.channel
            let program = channel.program
            let process = channel.process
            if let fixture = host as? OwnedProgramFixtures {
                journal.notebookRoot = process.scratch.appendingPathComponent(fixture.notebookID)
            } else if preview { journal.notebookRoot = process.scratch }
            var keep = false
            let first = try channel.claim()
            defer { channel.finish(keep: keep); actions.cancel() }
            return await withTaskCancellationHandler {
                do {
                    try Task.checkCancellation()
                    try channel.send(first: first, input: payload, dataRoot: dataRoot, actions: actions, comparing: journal.comparing)
                    var lastCallID: Int64 = 0
                    var bindingNames: (@Sendable (String) -> [String])?
                    for await event in process.events {
                        try Task.checkCancellation()
                        switch event {
                        case .ended(let detail): throw SenseFailure(code: "crashed", message: detail)
                        case .frame(let frame):
                            guard case .object(let fields) = try JSONValue.parse(frame.header), fields["id"] == .int(1),
                                  case .string(let type)? = fields["type"], frame.flags == (type == "app_call" ? 2 : 0) else {
                                throw SenseFailure(code: "bad_output", message: "Program helper sent an invalid message.")
                            }
                            if type == "failed" {
                                let failure = try JSONDecoder().decode(SenseFailure.self, from: JSONEncoder().encode(fields["failure"] ?? .null))
                                journal.fail(failure)
                                return journal.receipt()
                            }
                            if type == "program_done" {
                                try process.claimCompletion(1)
                                journal.complete(fields)
                                var receipt = journal.receipt()
                                if case .object(var result) = receipt {
                                    keep = result["status"] == .string("ok") || host is OwnedProgramFixtures
                                        && result["status"] == .string("stopped")
                                        && ["decide", "irreversible", "users_step", "would_card"].contains(result["reason"]?.stringValue ?? "")
                                    if program.kind == .turn {
                                        result["programReused"] = fields["programReused"]
                                        receipt = .object(result)
                                    }
                                }
                                return receipt
                            }
                            guard case .int(let callID)? = fields["callID"], callID > lastCallID else {
                                throw SenseFailure(code: "bad_output", message: "Program host calls require increasing callIDs.")
                            }
                            lastCallID = callID
                            if type == "binding_names", case .string(let space)? = fields["space"] {
                                let started = journal.comparing ? nil : try process.suspend(1)
                                let selected: [String]
                                if journal.comparing {
                                    let reply = try journal.answerFromHistory("bindings", space, args: Data("[]".utf8))
                                    selected = try JSONDecoder().decode([String].self, from: Data(reply.utf8))
                                } else {
                                    let names = try bindingNames ?? host.bindingNames()
                                    bindingNames = names
                                    selected = names(space)
                                    if execution.capture != nil,
                                       let encoded = try? JSONValue.array(selected.map(JSONValue.string)).serialize(pretty: false) {
                                        journal.remember("bindings", space, args: Data("[]".utf8), arguments: .array([]), out: encoded)
                                    }
                                }
                                if let started { try process.resume(1, since: started) }
                                try process.send(.object(["id": .int(1), "type": .string("binding_reply"),
                                    "callID": .int(callID), "names": .array(selected.map(JSONValue.string))]))
                                continue
                            }
                            if type == "script_log", case .string(let text)? = fields["text"] {
                                if !journal.comparing { journal.say(text) }
                                continue
                            }
                            var reply: String
                            if type == "app_call", case .string(let kind)? = fields["kind"],
                               case .string(let id)? = fields["action"],
                               case .int(let line)? = fields["line"] {
                                guard !["primitive", "state"].contains(kind) || program.isPart else {
                                    throw SenseFailure(code: "bad_output", message: "Only an ability reaches host primitives and host.state.")
                                }
                                let waitStarted = journal.comparing ? nil : try process.suspend(1)
                                if journal.comparing {
                                    reply = try journal.answerFromHistory(kind, id, args: frame.payload)
                                } else if program.kind == .turn, kind == "turn" {
                                    reply = try JSONValue.object(["ok": .bool(true), "value": try await host.reach(id, execution: execution)])
                                        .serialize(pretty: false)
                                } else {
                                    let arguments = try? JSONValue.parse(frame.payload)
                                    reply = await journal.call(kind: kind, id: id, arguments: arguments, line: Int(line))
                                    journal.remember(kind, id, args: frame.payload, arguments: arguments, out: reply)
                                }
                                if let waitStarted { try process.resume(1, since: waitStarted) }
                            } else { throw SenseFailure(code: "bad_output", message: "Program called an API outside its host profile.") }
                            if !journal.comparing, fields["kind"] != .string("state") { try process.renewProgress(1) }
                            try process.send(.object(["type": .string("host_reply"), "id": .int(1),
                                                      "callID": .int(callID)]), flags: 2, payload: Data(reply.utf8))
                        }
                    }
                    throw SenseFailure(code: "crashed", message: "Program helper ended before answering.")
                } catch {
                    journal.fail(process.failure ?? (error is CancellationError
                        ? SenseFailure(code: "cancelled", message: "Program cancelled.")
                        : (error as? SenseFailure) ?? SenseFailure(code: "crashed", message: error.localizedDescription)))
                    return journal.receipt()
                }
            } onCancel: { actions.cancel(); process.stop() }
        } catch {
            journal.fail((error as? SenseFailure) ?? (error is CancellationError
                ? SenseFailure(code: "cancelled", message: "Program cancelled.")
                : SenseFailure(code: "crashed", message: error.localizedDescription)))
            return journal.receipt()
        }
    }
    final class ActionTasks: Sendable {
        private struct State {
            var active: (task: Task<Void, Never>, reply: CheckedContinuation<JSONValue, Never>)?
            var cancelled = false
            var settling: [Task<Void, Never>] = []
        }
        private let state = Mutex(State())
        var isCancelled: Bool { state.withLock { $0.cancelled } }
        private static let cancellation = JSONValue.object([
            "status": .string("failed"), "reason": .string("cancelled"), "not_run_status": .string("cancelled"),
            "detail": .string("The turn was stopped while this call was running."),
        ])
        func perform(_ input: [String: JSONValue], host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> JSONValue {
            await call { await host.perform(input, execution: execution) }
        }
        func primitive(_ operation: String, arguments: JSONValue, preview: Bool, host: any OwnedProgramHostProfile,
            execution: OwnedProgramExecution) async -> JSONValue {
            await call {
                do { return try await host.primitive(operation, arguments: arguments, preview: preview, execution: execution) }
                catch {
                    let failure = (error as? SenseFailure) ?? SenseFailure(code: "failed", message: error.localizedDescription)
                    return .object(["status": .string("failed"), "reason": .string(failure.code),
                                    "detail": .string(failure.message), "effects": .string("unknown")])
                }
            }
        }
        private func call(_ operation: @escaping @Sendable () async -> JSONValue) async -> JSONValue {
            await withCheckedContinuation { continuation in
                state.withLock { state in
                    guard !state.cancelled, !Task.isCancelled else { continuation.resume(returning: Self.cancellation); return }
                    let task = Task {
                        let result = if Task.isCancelled { Self.cancellation } else { await operation() }
                        let reply = self.state.withLock { state in
                            defer { state.active = nil }
                            return state.active?.reply
                        }
                        reply?.resume(returning: result)
                    }
                    state.active = (task, continuation)
                }
            }
        }
        func cancel() {
            let action: Task<Void, Never>? = state.withLock { state in
                guard !state.cancelled else { return nil }
                state.cancelled = true
                if let active = state.active { state.settling.append(active.task) }
                return state.active?.task
            }
            action?.cancel()
        }
        func finish() async {
            cancel()
            let tasks = state.withLock { $0.settling }
            for task in tasks { await task.value }
        }
    }
    enum Outcome { case ok, preview, failed, stop, unclear, unconfirmed }
    static func classify(_ receipt: JSONValue, strict: Bool = false, write: Bool = false,
                         host: any OwnedProgramHostProfile)
        -> (outcome: Outcome, reason: String, detail: String) {
        guard case .object(let fields) = receipt else {
            guard strict, write else { return (.ok, "", "") }
            return (.unclear, "not_a_receipt", "It answered with no receipt, so whether it took effect can't be told.")
        }
        let inner: [String: JSONValue] = if case .object(let result)? = fields["result"] { result } else { [:] }
        func text(_ key: String) -> String {
            [fields[key], inner[key]].lazy.compactMap { $0?.scalarText }
                .first { !$0.isEmpty } ?? ""
        }
        let said = text("text").split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        let detail = String([text("detail"), text("message"), said].first { !$0.isEmpty }?.prefix(400) ?? "")
        let waiting = text("not_run_status")
        let evidence = host.evidence(receipt)
        let innerEvidence = host.evidence(fields["result"] ?? .null)
        if !waiting.isEmpty || evidence.waiting || innerEvidence.waiting {
            return (.stop, waiting.isEmpty ? "waiting_on_user" : waiting, detail)
        }
        if fields["status"] == .string("preview") {
            let refused = text("would_refuse")
            if fields["owner"] == .string("person") { return (.stop, refused.isEmpty ? "owners_call" : refused, detail) }
            if fields["would_card"] == .bool(true) { return (.stop, "would_card", detail) }
            return refused.isEmpty ? (.preview, "", detail) : (.failed, refused, detail)
        }
        if fields["status"] == .string("did_not_stick") { return (.failed, "did_not_stick", detail) }
        if fields["status"] == .string("needs_glass") { return (.stop, "needs_glass", String(text("reason").prefix(400))) }
        if evidence.successful {
            if !strict, evidence.verdict == .unconfirmed || innerEvidence.verdict == .unconfirmed {
                let reason = text("reason")
                return (.unconfirmed, reason.isEmpty ? "outcome_unknown" : reason,
                        detail.isEmpty ? "The call reported an unconfirmed outcome." : detail)
            }
            guard strict, let fault = strictFault(fields, write: write, host: host, outer: evidence) else { return (.ok, "", detail) }
            return (.unclear, fault, detail.isEmpty ? "Its receipt is not a clear success (\(fault))." : detail)
        }
        if !strict, evidence.verdict == .unconfirmed {
            return (.unconfirmed, "outcome_unknown", detail.isEmpty ? "The call ran and its effect is unconfirmed." : detail)
        }
        let reason = [text("reason"), text("failure_code")].first { !$0.isEmpty && !$0.contains(" ") } ?? "failed"
        return (host.floorReasons.contains(reason) ? .stop : .failed, reason, detail)
    }
    static func strictFault(_ fields: [String: JSONValue], write: Bool, host: any OwnedProgramHostProfile, outer: OwnedProgramReceiptEvidence) -> String? {
        for (depth, at) in resultChain(fields).enumerated() {
            let evidence = depth == 0 ? outer : host.evidence(.object(at))
            let status = JSONValue.trimmedScalarTextOrEmpty(at["status"]).lowercased()
            let reason = JSONValue.trimmedScalarTextOrEmpty(at["reason"])
            let effects = reportedEffect(at["effects"])
            if evidence.verdict == .failed {
                return reason.isEmpty || reason.contains(" ") ? "failed" : reason
            }
            if evidence.pending { return "status_\(status)" }
            if at["dry_run"] == .bool(true) || at["dryRun"] == .bool(true) { return "dry_run" }
            if let effects, effects == .unknown || effects == .partial { return "effects_\(effects.rawValue)" }
            if evidence.effectUnconfirmed {
                return "effect_unconfirmed"
            }
            guard write, evidence.verdict != .succeeded, depth == 0 || !status.isEmpty else { continue }
            return status.isEmpty ? "no_success_said" : "status_\(status)"
        }
        return nil
    }
    static func resultChain(_ fields: [String: JSONValue]) -> [[String: JSONValue]] {
        var chain = [fields]
        while case .object(let inner)? = chain.last?["result"] { chain.append(inner) }
        return chain
    }
    package static func reportedEffect(_ value: JSONValue?) -> ToolFailureError.Effects? {
        value.map { .init(reported: $0.stringValue ?? "") }
    }

    package static func effects(_ fields: [String: JSONValue]) -> ToolFailureError.Effects? {
        ToolFailureError.Effects.merge(resultChain(fields).compactMap { reportedEffect($0["effects"]) })
    }
    static let returnedNames = ["approval_id", "message_id", "run_id", "request_id", "id", "version", "page_version", "handle", "agent", "setting"]

    static func returnedIDs(_ receipt: JSONValue) -> [String: JSONValue] {
        let names = returnedNames
        var found: [String: JSONValue] = [:]
        var level: [[String: JSONValue]] = if case .object(let fields) = receipt { [fields] } else { [] }
        while !level.isEmpty {
            for fields in level {
                for name in names where found[name] == nil {
                    switch fields[name] {
                    case .string(let id)? where !id.isEmpty: found[name] = .string(id)
                    case .int(let id)?: found[name] = .int(id)
                    default: break
                    }
                }
            }
            level = level.flatMap { fields in
                fields.filter { !["underlying_call", "side_effects", "args"].contains($0.key) }.sorted { $0.key < $1.key }
                    .compactMap { if case .object(let inner) = $0.value { inner } else { nil } }
            }
        }
        return found
    }
    public struct ScriptError: Error {
        public let reason: String
        public let detail: String
        public let tryInstead: JSONValue?
        public init(reason: String, detail: String, tryInstead: JSONValue? = nil) {
            self.reason = reason; self.detail = detail; self.tryInstead = tryInstead
        }
    }
    public struct Replay: Sendable {
        public let journal: [JSONValue]
        public let answer: JSONValue
        public let recheckReads: Bool
        let comparing: Bool
        package init(history: [JSONValue]) {
            journal = history
            answer = .null
            recheckReads = false
            comparing = true
        }
        public init(journal: [JSONValue], answer: JSONValue, recheckReads: Bool = true) {
            self.journal = journal; self.answer = answer; self.recheckReads = recheckReads; comparing = false
        }
    }
    static func readValue(_ out: String) -> JSONValue {
        guard case .object(var fields)? = try? JSONValue.parse(Data(out.utf8)) else { return .string(out) }
        for key in ["n", "line"] { fields.removeValue(forKey: key) }
        return fields["value"] ?? .object(fields)
    }
    public static func ownVersions(_ journal: [JSONValue]) -> [String] {
        journal.compactMap { entry -> String? in
            guard case .object(let fields) = entry, case .array(let call)? = fields["call"], let kind = call.first,
                  case .string(let out)? = fields["out"], case .object(let value) = readValue(out) else { return nil }
            return (kind == .string("read") ? value["version"] : value["page_version"])?.scalarText
        }
    }
    static func target(_ entry: JSONValue, host: any OwnedProgramHostProfile) throws -> (page: String, item: String?, write: Bool)? {
        guard case .object(let fields) = entry, case .array(let call)? = fields["call"], call.count > 2,
              case .string(let kind) = call[0], case .string(let id) = call[1], case .string(let raw) = call[2] else { return nil }
        guard case .array(let given)? = try? JSONValue.parse(Data(raw.utf8)) else { return nil }
        func lower(_ value: JSONValue?) -> String? { value?.scalarText?.lowercased() }
        if kind == "read", let page = lower(given.first) { return (page, given.count > 1 ? lower(given[1]) : nil, false) }
        guard ["action", "primitive"].contains(kind),
              let action = try kind == "primitive" ? host.primitiveAction(id) : host.action(id) else { return nil }
        let args: [String: JSONValue] = if case .object(let named)? = given.first { named } else { [:] }
        guard let page = action.page == "*" ? lower(args["page"]) : action.page.lowercased() else { return nil }
        return (page, lower(args["handle"]) ?? lower(args["id"]) ?? lower(args["item"]), !action.readOnly(args))
    }
    public static func versionScope(_ version: String) -> String {
        version.split(separator: "@", maxSplits: 1).first.map(String.init) ?? version
    }
    static func brief(_ out: String) -> JSONValue {
        let value = readValue(out)
        if case .object(let fields) = value, let version = fields["version"] { return version }
        return (try? CallLedger.measured(value)).map(JSONValue.object) ?? .object(["result_bytes": .null])
    }
}

extension OwnedProgramRunner.Held {
    public func step(input: JSONValue, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> JSONValue {
        await runner.run(.held(self), input: .supplied(input), preview: false, replay: nil, host: host, execution: execution).receipt
    }
}
