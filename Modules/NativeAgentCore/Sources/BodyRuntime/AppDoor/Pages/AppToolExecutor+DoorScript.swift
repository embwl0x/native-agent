import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
import Synchronization
// Blueprint: | `AppToolExecutor+DoorScript.swift` | Run gated scripts, prove closing words, show safe read shapes on TypeError and withhold handles superseded by new steering sources |

extension AppToolExecutor {
    @MainActor
    func doorScriptClosing(_ source: String, input: [String: JSONValue], surface: String, turn: Turn,
                           execution: AppActionExecution) async -> JSONValue {
        let closing = input.filter { ToolNameAliases.appDeedKeys.contains($0.key) || $0.key == "preview" }
        if let refused = Self.doorClosingMalformed(closing, reason: "invalid_script", infers: true,
                                                   knows: { Int($0).map { $0 >= 1 } == true }) {
            return refused
        }
        let heard = closing["then_say"] == nil ? nil : DoorScriptHeard()
        let ran = Self.previewApproval(await doorScript(source, input: input, surface: surface, turn: turn, execution: execution, heard: heard),
            preview: input["preview"] == .bool(true))
        if let heard { return await Self.doorScriptSaid(ran, closing: closing, heard: heard.taken(), turn: turn) }
        guard execution.notesSnapshot == nil, case .string(let own)? = ran.objectValue?["returned"]?.objectValue?["say"], !own.isEmpty else { return ran }
        return await Self.doorScriptSaid(ran, closing: closing.merging(["then_say": .string(own.trimmingCharacters(in: .whitespacesAndNewlines))]) { _, new in new },
                                         heard: nil, turn: turn)
    }

    @MainActor
    private static func doorScriptSaid(_ ran: JSONValue, closing: [String: JSONValue],
                                       heard: [(input: [String: JSONValue], receipt: JSONValue)]?, turn: Turn) async -> JSONValue {
        guard case .object(var fields) = ran else { return ran }
        let rows = fields["calls"]?.arrayValue ?? []
        let reply = ToolResult(ran)
        func label(_ row: JSONValue) -> String {
            let call = JSONValue.trimmedScalarTextOrEmpty(row.objectValue?["call"])
            return "call " + (row.objectValue?["n"]?.scalarText ?? "?") + (call.isEmpty ? "" : " (\(call))")
        }
        func reads(_ row: JSONValue) -> Bool {
            row.objectValue?["read_only"] == .bool(true) && (row.objectValue?["effects"] ?? .string("none")) == .string("none")
        }
        func landed(_ row: JSONValue) -> Bool {
            guard let call = row.objectValue else { return false }
            return call["status"] == .string("ok") && call["would_card"] != .bool(true)
                && (call["card_id"] ?? .null) == .null && (call["side_effects"] ?? .null) == .null
        }
        func whole(_ call: (input: [String: JSONValue], receipt: JSONValue), _ row: JSONValue) -> Bool {
            let receipt = call.receipt, said = ToolResult(call.receipt)
            guard row.objectValue?["execution"] != .string("held") else { return false }
            return said.outcome == .succeeded && !said.isOpen && !ChatToolOutcome.neverRan(receipt) && !ChatToolOutcome.effectsUnknown(receipt)
                && (said.effects == nil || said.effects == ToolFailureError.Effects.none)
                && said.status != "partial" && receipt.objectValue?["partial"] != .bool(true)
                && !ChatToolOutcome.isWaitingApproval(receipt) && !said.isWaitingInteraction
                && (receipt.objectValue?["read_only"]?.boolValue ?? reads(row))
                && (call.input["actions"] ?? .null) == .null && (call.input["script"] ?? .null) == .null
                && ChatToolOutcome.hasReadEvidence(receipt, completeOnly: true, withinPage: true, verdict: said.outcome)
        }
        let proven = heard ?? []
        let tied = heard == nil || proven.count == rows.count && zip(proven, rows).allSatisfy { call, row in
            guard let measured = try? CallLedger.measured(call.receipt) else { return false }
            return measured["result_digest"] == row.objectValue?["result_digest"] && measured["result_bytes"] == row.objectValue?["result_bytes"]
        }
        let owed = ["stopped", "error", "handed_back", "needs_me", "continuation"].contains { (fields[$0] ?? .null) != .null }
        let settled = !Task.isCancelled && !owed && fields["status"] == .string("ok") && fields["execution"] == .string("executed")
            && reply.outcome == .succeeded && !reply.isOpen && !ChatToolOutcome.neverRan(ran) && !ChatToolOutcome.effectsUnknown(ran)
            && reply.effects != .partial && fields["partial"] != .bool(true) && !ChatToolOutcome.isWaitingApproval(ran) && !reply.isWaitingInteraction
            && rows.allSatisfy(landed) && tied
        let changed = rows.first(where: { !reads($0) }).map(label) ?? (fields["effects"] == .string("none") ? nil : "the script")
        let part = zip(proven, rows).first(where: { !whole($0.0, $0.1) }).map { label($0.1) }
        let proof = DoorClosingProof(
            previewed: closing["preview"] == .bool(true) || fields["preview"] == .bool(true) || fields["execution"] == .string("preview")
                || rows.contains { $0.objectValue?["status"] == .string("preview") },
            settled: settled,
            unproven: heard == nil ? nil : rows.isEmpty ? "the script made no call, so nothing the host read proves its words"
                : changed.map { "\($0) changed something, and a script's calls carry no expect" }
                ?? part.map { "\($0) did not come back as a complete read" },
            permanent: doorFinal(ran) ? (rows.first(where: { $0.objectValue?["irreversible"] == .bool(true) }).map(label) ?? "the script") : nil,
            onlyRead: fields["effects"] == .string("none"),
            came: Dictionary(uniqueKeysWithValues: proven.enumerated().map { ($0.offset + 1, ToolResult.stepAnswer($0.element.receipt)) }),
            names: [:], steps: proven.count, own: heard == nil)
        fields["then_say"] = await doorClosing(rows.count == 1 && heard != nil ? doorClosingSlots(closing, from: "1") : closing, proof, turn: turn)
        return .object(fields)
    }

    static func previewApproval(_ value: JSONValue, preview: Bool) -> JSONValue {
        guard preview, case .object(var fields) = value else { return value }
        if fields["status"] == .string("preview") || fields["execution"] != .string("not_run") {
            fields["execution"] = .string("preview")
        } else if fields["would_refuse"] == nil {
            fields["would_refuse"] = fields["reason"] ?? fields["failure_code"]
        }
        fields["effects"] = .string("none")
        if fields["would_card"] == nil { fields["would_card"] = .bool(false) }
        fields["approver"] = fields["would_card"] == .bool(true) ? .string("owner") : .null
        return .object(fields)
    }
    @MainActor
    private func doorScript(_ source: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution,
                            heard: DoorScriptHeard?) async -> JSONValue {
        guard let perform = execution.perform else {
            return Self.doorRefusal("door_unavailable",
                "This call did not come from inside a chat turn, so it has no gate to pass. Nothing ran.",
                remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
        }
        let session = input["__session_id"]
        let preview = input["preview"] == .bool(true)
        let turn = preview ? turn.with(\.doorPreview, .program("script")) : turn
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        var scriptExecution = execution
        scriptExecution.notesSnapshot = DoorNotesSnapshot()
        scriptExecution.invocation[SessionHistoryReader.SearchHits.self] = SessionHistoryReader.SearchHits()
        scriptExecution.invocation[DispatchTracePages.self] = DispatchTracePages()
        let heldExecution = scriptExecution
        let answered = turn.partID == nil && execution.notesSnapshot == nil ? DoorScriptAnswered() : nil
        let sources = turn.peerSteering?.checkpointSources
        let ran = await AppScriptRunner.run(source: source, preview: preview, dataRoot: root, jobStore: agentJobs.store, surface: surface, turn: turn, execution: heldExecution) { call,
            callTurn, callExecution in
            var call = call
            if let session { call["__session_id"] = session }
            let result: JSONValue
            do {
                var scoped = callTurn
                let previewing = preview || call["preview"] == .bool(true)
                if !previewing, turn.partID == nil, call["action"] == .string("result.page"),
                   let handle = call["args"]?.objectValue?["result_handle"]?.stringValue, ScriptObservations.names(handle) {
                    scoped[ScriptObservations.Lookup.self] = .init(surface: surface)
                }
                let first = try await perform("app", call, scoped, callExecution)
                if let lookup = scoped[ScriptObservations.Lookup.self] {
                    result = lookup.deliver(first, turn: callTurn, answered: answered)
                } else if previewing {
                    result = first
                } else {
                    result = (try? await TurnEngine.followDeterminedRead(first, isError: false,
                        asked: "app", input: call, turn: callTurn, cancelFlagPath: callTurn.cancelFlagPath) { input, _ in
                            try await TurnTraceContext.$automaticOrigin.withValue("body") {
                                try await perform("app", input, callTurn, callExecution)
                            }
                        })?.0 ?? first
                }
            } catch { result = ChatToolOutcome.failure(error: error, tool: "app") }
            heard?.hear(call, result)
            answered?.hear(call, result)
            return result
        }
        let receipt = sources == turn.peerSteering?.checkpointSources ? ran
            : ScriptObservations.afterSourceChange(ran, turn: turn, surface: surface)
        return answered?.told(receipt, turn: turn, surface: surface) ?? receipt
    }
}

private final class DoorScriptAnswered: Sendable {
    private enum Shape: Sendable {
        case fresh(String)
        indirect case held(ScriptObservations.Lookup, Turn, String, JSONValue?)
    }
    private typealias Entry = (action: String, shape: Shape)
    private let shapes = Mutex<[Entry]>([])
    func held(_ lookup: ScriptObservations.Lookup, turn: Turn, handle: String, page: JSONValue) {
        let key = "result.page " + handle
        shapes.withLock { seen in
            guard seen.count < 6, !seen.contains(where: { $0.action == key }) else { return }
            seen.append((key, .held(lookup, turn, handle, page.objectValue?["value"] == nil ? page : nil)))
        }
    }
    func hear(_ input: [String: JSONValue], _ receipt: JSONValue) {
        guard let action = input["action"]?.stringValue,
              !["preview", "not_run", "held"].contains(receipt.objectValue?["execution"]?.stringValue ?? "") else { return }
        func needed(_ seen: [Entry]) -> Bool {
            seen.count < 6 && !seen.contains { $0.action == action }
        }
        guard shapes.withLock({ needed($0) }), ToolResult(receipt).outcome == .succeeded else { return }
        let answer = ToolResult.stepAnswer(receipt)
        guard !Self.redacted(answer), let shape = ActionAnswers.shape(answer, for: action) else { return }
        shapes.withLock { shapes in
            guard needed(shapes) else { return }
            shapes.append((action, .fresh(shape)))
        }
    }
    fileprivate static func redacted(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let fields): fields["redacted"] == .bool(true) || fields.values.contains(where: redacted)
        case .array(let items): items.contains(where: redacted)
        default: false
        }
    }
    private static func successfulRead(_ row: JSONValue) -> Bool {
        guard let call = row.objectValue else { return false }
        return call["read_only"] == .bool(true) && call["status"] == .string("ok")
            && (call["side_effects"] ?? .null) == .null && (call["card_id"] ?? .null) == .null && call["would_card"] != .bool(true)
    }
    func told(_ ran: JSONValue, turn: Turn, surface: String) -> JSONValue {
        guard case .object(var fields) = ran, fields["status"] == .string("error"), case .object(let error)? = fields["error"],
              error["origin"] == .string("javascript"), error["n"] == nil,
              error["message"]?.scalarText?.hasPrefix("TypeError") == true else { return ran }
        var lines: [String: JSONValue] = [:]
        for (key, shape) in shapes.withLock({ $0 }) {
            switch shape {
            case .fresh(let line): lines[key] = .string(line)
            case .held(let lookup, let turn, let handle, let page):
                guard let observation = lookup.read(handle, turn: turn),
                      let coverage = observation.stamp.objectValue?["coverage"]?.stringValue,
                      fields["observations"]?.arrayValue?.contains(where: { $0.objectValue?["held"] == observation.stamp }) == true else { continue }
                let answer = page ?? .object(["value": observation.value, "source_call": observation.source])
                guard !Self.redacted(answer) else { continue }
                let field = page == nil ? "value" : "selected"
                if let value = answer.objectValue?[field],
                   let line = ActionAnswers.shape(value, for: observation.source.objectValue?["action"]?.stringValue) {
                    lines[key] = .string("held (source \(coverage)) \(field){\(line)}")
                } else if let line = ActionAnswers.shape(answer, for: "result.page") {
                    lines[key] = .string("held (source \(coverage)) \(line)")
                }
            }
        }
        if !lines.isEmpty { fields["answered"] = .object(lines) }
        if fields["effects"] == .string("none"), fields["notebook_changed"] == .bool(false),
           error["instruction"] == nil, error["remedy"] == nil,
           var remedy = fields["remedy"]?.objectValue, remedy["kind"] == .string("read_ledger"),
           let calls = fields["calls"]?.arrayValue, calls.allSatisfy(Self.successfulRead),
           let notes = fields["observations"]?.arrayValue {
            let refs = ScriptObservations.recoverable(notes, turn: turn, surface: surface)
            if !refs.isEmpty {
                remedy["instruction"] = .string("Fix the script using this turn's saved reads " + refs.joined(separator: ", ")
                    + ". Use app.result.page({result_handle: handle}).value for the original read. Call its source for fresh state.")
                fields["remedy"] = .object(remedy)
            }
        }
        return .object(fields)
    }
}

private final class DoorScriptHeard: Sendable {
    private let calls = Mutex<[(input: [String: JSONValue], receipt: JSONValue)]>([])
    func hear(_ input: [String: JSONValue], _ receipt: JSONValue) { calls.withLock { $0.append((input, receipt)) } }
    func taken() -> [(input: [String: JSONValue], receipt: JSONValue)] { calls.withLock { $0 } }
}

final class ScriptObservations: NativeAgentCore.TurnPart, Sendable {
    static let unset: ScriptObservations? = nil
    let turnID: String
    private let prefix = "o" + String(UUID().uuidString.lowercased().prefix(6)) + "-"
    private static let limit = 8 * 1024 * 1024

    init(_ turnID: String) { self.turnID = turnID }

    static func names(_ handle: String) -> Bool {
        handle.trimmingCharacters(in: .whitespacesAndNewlines).range(of: "^o[0-9a-f]{6}-[0-9]+$", options: .regularExpression) != nil
    }

    static func reused(in receipt: JSONValue) -> Bool {
        receipt.objectValue?["observations"]?.arrayValue?.contains { $0.objectValue?["held"] != nil } == true
    }

    fileprivate struct Scope: Sendable, Equatable {
        let root: URL
        let id, run, surface, principal, policy: String
        let session, verified, part: String?
        let fileRoot: URL?
        let fileWrite: Bool?
        let admission: ModelAdmission?
        let ceiling: ICloudChatFileAccessPolicy.Ceiling
        let origin: ChatMessageOrigin?
        let envelope: TurnEnvelope?
        let steering: JSONValue
        let trusted: [String]
        let untrusted: Bool

        init?(_ turn: Turn, surface: String) {
            guard let policy = try? TrustCenter(dataRoot: turn.dataRoot).loadAuthorizationSnapshotChecked().policy,
                  let digest = try? JSONValue.object(policy).serializedSHA256() else { return nil }
            self.policy = digest
            root = turn.dataRoot
            id = turn.id
            run = turn.run
            self.surface = surface
            principal = turn.originPrincipal
            session = turn.session
            verified = turn.verifiedSessionID
            part = turn.partID
            fileRoot = turn.fileReach?.root
            fileWrite = turn.fileReach?.write
            admission = turn.admission
            ceiling = turn.fileAccessCeiling
            origin = turn.origin
            envelope = turn.envelope
            steering = PeerDataTaint.carriedRecord(turn: turn, surface: surface)
            let authority = turn.steeringAuthority
            trusted = authority.trusted
            untrusted = authority.untrusted
        }
    }

    struct Observation: Sendable {
        let name: String
        let value, source, stamp: JSONValue
        let bytes: Int
        fileprivate let scope: Scope
    }

    private struct State {
        var closed = false
        var count = 0
        var bytes = 0
        var kept: [Observation] = []
    }
    private let state = Mutex(State())
    func close() { state.withLock { $0 = State(closed: true) } }

    fileprivate static func afterSourceChange(_ receipt: JSONValue, turn: Turn, surface: String) -> JSONValue {
        guard let store = current(turn), case .object(var fields) = receipt,
              case .array(var notes)? = fields["observations"] else { return receipt }
        let steering = PeerDataTaint.carriedRecord(turn: turn, surface: surface)
        let changed = store.state.withLock { state in
            Set(state.kept.compactMap { $0.scope.steering == steering ? nil : $0.name })
        }
        for index in notes.indices {
            guard case .object(var note) = notes[index], let name = note["result_handle"]?.stringValue,
                  changed.contains(name) else { continue }
            note["result_handle"] = nil
            note["shape"] = nil
            note["not_held"] = .string("The sources steering this turn changed during the script.")
            notes[index] = .object(note)
        }
        fields["observations"] = .array(notes)
        return .object(fields)
    }

    fileprivate static func recoverable(_ notes: [JSONValue], turn: Turn, surface: String) -> [String] {
        guard let store = current(turn), let scope = Scope(turn, surface: surface) else { return [] }
        let kept = store.state.withLock { $0.kept }
        var refs: [String] = []
        for note in notes {
            guard let fields = note.objectValue, fields["not_held"] == nil, let n = fields["n"]?.integerValue else { continue }
            let stamp = fields["held"]?.objectValue ?? fields
            guard let handle = stamp["result_handle"]?.stringValue,
                  let saved = kept.first(where: { $0.name == handle && $0.scope == scope }),
                  let coverage = saved.stamp.objectValue?["coverage"]?.stringValue,
                  !DoorScriptAnswered.redacted(saved.value), !DoorScriptAnswered.redacted(saved.source) else { continue }
            refs.append("#\(n) \(handle) (\(coverage))")
            if refs.count == 6 { break }
        }
        return refs
    }

    private static func current(_ turn: Turn) -> ScriptObservations? {
        guard let store = turn[ScriptObservations.self], store.turnID == turn.id, turn.doorPreview == nil else { return nil }
        return store
    }

    func begin(turn: Turn, surface: String) -> OwnedProgramExecution.RecordRead {
        let scope = Scope(turn, surface: surface)
        return { [self] input, receipt, answer in
            if input["action"] == .string("result.page"), answer.objectValue?["execution"] == .string("held"),
               let held = answer.objectValue?["held"] {
                return ["held": held]
            }
            guard !ChatToolOutcome.neverRan(receipt), receipt.objectValue?["repeat_note"] == nil else { return nil }
            guard let scope else { return ["not_held": .string("The reading authority was unavailable.")] }
            let at = Date().ISO8601Format(.init(includingFractionalSeconds: true))
            let call = input.filter { !$0.key.hasPrefix("__") }
            let source = TurnTraceRedactor.redactValue(.object(MacInjectionArgRedaction.redacted(tool: "app", input: call, turn: turn)))
            let tool = ToolNameAliases.ranTool("app", input: input)
            let masked = MacInjectionResultRedaction.redacted(tool: tool,
                result: MacScreenViewResultRedaction.redacted(tool: tool, result: answer), turn: turn)
            let redacted = TurnTraceRedactor.redactValue(masked)
            guard let encoded = try? redacted.serialize(pretty: false),
                  let sourceBytes = try? source.serializedData(pretty: false).count else { return ["not_held": .string("Unreadable JSON.")] }
            let text = ChatSecretRedactor.redactText(encoded)
            guard let value = (text == encoded ? redacted : (try? JSONValue.parse(Data(text.utf8)))) else {
                return ["not_held": .string("Redaction left no structured answer.")]
            }
            let bytes = text.utf8.count + sourceBytes
            let marks = [receipt.objectValue, receipt.objectValue?["result"]?.objectValue, value.objectValue].compactMap { $0 }
            let clipped = marks.contains { fields in
                fields["full_result_retained"] == .bool(false) || fields["reply_truncated"] == .bool(true)
                    || (fields["omitted_bytes"]?.integerValue ?? 0) > 0
                    || fields.contains { key, value in
                        (key == "truncated" || key.hasSuffix("_truncated")) && (value == .bool(true) || value.arrayValue?.isEmpty == false)
                    }
            }
            let partial = marks.contains { AppToolExecutor.doorReadsOn($0, list: nil) == true }
            let shape = ActionAnswers.shape(value, for: input["action"]?.stringValue).map(JSONValue.string)
                ?? CallLedger.shape(value, compact: true)
            return state.withLock { state in
                guard !state.closed else { return nil }
                state.count += 1
                let name = prefix + String(state.count)
                var note: [String: JSONValue] = ["result_handle": .string(name), "observed_at": .string(at),
                    "coverage": .string(clipped ? "clipped" : partial ? "partial" : "complete")]
                let stamp = JSONValue.object(note)
                note["shape"] = shape
                note["bytes"] = .int(Int64(text.utf8.count))
                guard bytes <= Self.limit else {
                    note["not_held"] = .string("This observation alone exceeds 8 MiB.")
                    return note
                }
                var dropped: [JSONValue] = []
                while state.bytes + bytes > Self.limit || state.kept.count >= 256 {
                    let old = state.kept.removeFirst()
                    state.bytes -= old.bytes
                    dropped.append(.string(old.name))
                }
                if !dropped.isEmpty { note["dropped"] = .array(dropped) }
                state.kept.append(Observation(name: name, value: value, source: source, stamp: stamp, bytes: bytes, scope: scope))
                state.bytes += bytes
                return note
            }
        }
    }

    final class Lookup: NativeAgentCore.TurnPart, Sendable {
        static let unset: Lookup? = nil
        private let surface: String
        private let answer = Mutex<(Observation, JSONValue)?>(nil)
        init(surface: String) { self.surface = surface }

        func read(_ handle: String, turn: Turn) -> Observation? {
            guard let store = ScriptObservations.current(turn),
                  let found = store.state.withLock({ $0.kept.first { $0.name == handle } }),
                  found.scope == Scope(turn, surface: surface) else { return nil }
            return found
        }

        func receipt(_ observation: Observation, _ page: JSONValue) -> JSONValue {
            guard ToolResult(page).said("completed") else { return page }
            answer.withLock { $0 = (observation, page) }
            return .object(["status": .string("completed"), "effects": .string("none"), "execution": .string("held"),
                "held": observation.stamp, "recovery_only": .bool(true)])
        }

        fileprivate func deliver(_ receipt: JSONValue, turn: Turn, answered: DoorScriptAnswered?) -> JSONValue {
            let delivery = answer.withLock { held in
                defer { held = nil }
                return held
            }
            guard let (observation, page) = delivery, ToolResult(receipt).outcome == .succeeded,
                  !ChatToolOutcome.isWaitingOnPerson(receipt) else { return receipt }
            guard case .object(var fields) = receipt, fields["held"] == observation.stamp,
                  read(observation.name, turn: turn) != nil else { return Self.unavailable }
            fields.merge(page.objectValue ?? [:]) { own, _ in own }
            fields["version"] = nil
            answered?.held(self, turn: turn, handle: observation.name, page: page)
            return .object(fields)
        }

        static var unavailable: JSONValue {
            .object(["status": .string("refused"), "effects": .string("none"), "reason": .string("observation_unavailable"),
                "detail": .string("This observation is unavailable in this script. Call its source only if you want a fresh read.")])
        }
    }
}
