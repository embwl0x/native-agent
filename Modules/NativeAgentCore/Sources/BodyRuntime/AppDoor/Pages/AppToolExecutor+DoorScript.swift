import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
import Synchronization
// Blueprint: | `AppToolExecutor+DoorScript.swift` | Run gated scripts, give a script that threw the values it had read, and withhold handles superseded by new steering sources |

extension AppToolExecutor {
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
    func doorScript(_ source: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) async -> JSONValue {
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
        let heldExecution = scriptExecution
        let sources = turn.peerSteering?.checkpointSources
        let ran = await AppScriptRunner.run(source: source, preview: preview, dataRoot: root, jobStore: agentJobs.store, surface: surface,
            scope: execution.notesSnapshot == nil ? session?.scalarText ?? turn.verifiedSessionID ?? "" : nil, turn: turn, execution: heldExecution) { call,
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
                    result = lookup.deliver(first, turn: callTurn)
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
            return result
        }
        let receipt = sources == turn.peerSteering?.checkpointSources ? ran
            : ScriptObservations.afterSourceChange(ran, turn: turn, surface: surface)
        return turn.partID == nil && execution.notesSnapshot == nil ? ScriptObservations.bringingReads(receipt, script: source, turn: turn, surface: surface) : receipt
    }
}

final class ScriptObservations: NativeAgentCore.TurnPart, Sendable {
    static let unset: ScriptObservations? = nil
    let turnID: String
    private let prefix = "o" + String(UUID().uuidString.lowercased().prefix(6)) + "-"
    private static let limit = Reach.held
    private static let receiptRoom = 4_096

    init(_ turnID: String) { self.turnID = turnID }

    static func names(_ handle: String) -> Bool {
        handle.trimmingCharacters(in: .whitespacesAndNewlines).range(of: "^o[0-9a-f]{6}-[0-9]+$", options: .regularExpression) != nil
    }

    static func reused(in receipt: JSONValue) -> Bool {
        receipt.objectValue?["observations"]?.arrayValue?.contains { $0.objectValue?["held"] != nil } == true
    }

    struct Scope: Sendable, Equatable {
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
            part = turn.abilityID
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
        let receipt: String?
        let value, source, stamp: JSONValue
        let bytes: Int
        let masked: Bool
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

    static func checking(_ action: String, args: JSONValue?, turn: Turn, surface: String) -> (@Sendable (JSONValue) -> JSONValue?)? {
        guard turn.partID == nil, turn.abilityID == nil, TurnTraceContext.automaticOrigin == nil,
              let store = current(turn) else { return nil }
        let observe = store.begin(turn: turn, surface: surface)
        let call: [String: JSONValue] = ["action": .string(action), "args": args ?? .object([:])]
        return { receipt in
            guard ToolResult(receipt).outcome == .succeeded else { return nil }
            let value = ToolResult.stepAnswer(receipt)
            guard let fields = value.objectValue,
                  let suffix = MakeStudio.Evidence.checkedSuffix(call, answer: fields, coverage: coverage(receipt, value: value)),
                  let note = observe(call, receipt, value), note["not_held"] == nil,
                  let name = note["result_handle"]?.stringValue,
                  let read = Lookup(surface: surface).read(name, turn: turn), !read.masked else { return nil }
            return .array([.string(name + suffix)])
        }
    }

    fileprivate static func bringingReads(_ ran: JSONValue, script: String, turn: Turn, surface: String) -> JSONValue {
        guard case .object(var fields) = ran, case .array(var notes)? = fields["observations"], !notes.isEmpty,
              let store = current(turn), let kept = store.available(turn: turn, surface: surface) else { return ran }
        for index in notes.indices {
            guard case .object(var note) = notes[index], let name = note["result_handle"]?.stringValue,
                  let read = kept[name], !read.masked, let call = read.source.objectValue, let answer = read.value.objectValue,
                  let coverage = read.stamp.objectValue?["coverage"]?.stringValue,
                  let suffix = MakeStudio.Evidence.checkedSuffix(call, answer: answer, coverage: coverage) else { continue }
            note["checked"] = .array([.string(name + suffix)])
            notes[index] = .object(note)
        }
        fields["observations"] = .array(notes)
        let named = JSONValue.object(fields)
        guard fields["status"] == .string("error"), fields["effects"] == .string("none"),
              let error = fields["error"]?.objectValue, error["origin"] == .string("javascript"), error["reason"] != .string("unreadable_return"),
              let size = modelBytes(TurnEngine.modelReceipt(named, name: "app", input: ["script": .string(script)])) else { return named }
        var room = ProviderToolResultPage.defaultMaxUTF8Bytes - receiptRoom - size, held = false
        for index in notes.indices.reversed() {
            guard case .object(var note) = notes[index], note["not_held"] == nil, let handle = note["result_handle"]?.stringValue,
                  let read = kept[handle] else { continue }
            held = true
            guard !read.masked, let bytes = modelBytes(read.value), bytes <= room else { continue }
            note["value"] = read.value
            notes[index] = .object(note)
            room -= bytes
        }
        guard held else { return named }
        fields["observations"] = .array(notes)
        if var remedy = fields["remedy"]?.objectValue, remedy["kind"] == .string("read_ledger"), let instruction = remedy["instruction"]?.stringValue {
            remedy["instruction"] = .string(instruction + " What it read is in reads: work from a value there, open a read without one in a script "
                + "by in_script or reads[key] (checked before #). Reread only for fresh state.")
            fields["remedy"] = .object(remedy)
        }
        return .object(fields)
    }

    private static func modelBytes(_ value: JSONValue) -> Int? {
        try? TurnEngine.localTimes(value).receiptText().utf8.count
    }

    private static func redacted(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let fields): fields["redacted"] == .bool(true) || fields.values.contains(where: redacted)
        case .array(let items): items.contains(where: redacted)
        default: false
        }
    }

    static func current(_ turn: Turn) -> ScriptObservations? {
        guard let store = turn[ScriptObservations.self], store.turnID == turn.id, turn.doorPreview == nil else { return nil }
        return store
    }

    static func coverage(_ receipt: JSONValue, value: JSONValue) -> String {
        let answers: [JSONValue] = [receipt, receipt.objectValue?["result"], value].compactMap { $0 }
        let marks = answers.compactMap(\.objectValue)
        func clippedRows(_ field: JSONValue) -> Bool {
            field.arrayValue?.contains { row in
                guard let fields = row.objectValue else { return false }
                return AppScriptRunner.Host.cut(fields) != nil
            } == true
        }
        if marks.contains(where: { AppScriptRunner.Host.cut($0) != nil })
            || answers.contains(where: clippedRows)
            || marks.contains(where: { $0.values.contains(where: clippedRows) }) { return "clipped" }
        if marks.contains(where: { AppToolExecutor.doorReadsOn($0) == true }) { return "partial" }
        return "complete"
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
            let hidden = value != answer || source != .object(call) || Self.redacted(value) || Self.redacted(source)
            let coverage = Self.coverage(receipt, value: value)
            let shape = ActionAnswers.shape(value, for: input["action"]?.stringValue).map(JSONValue.string)
                ?? CallLedger.shape(value, compact: true)
            return state.withLock { state in
                guard !state.closed else { return nil }
                state.count += 1
                let name = prefix + String(state.count)
                var note: [String: JSONValue] = ["result_handle": .string(name), "observed_at": .string(at),
                    "coverage": .string(coverage)]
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
                state.kept.append(Observation(name: name, receipt: (receipt.objectValue?["dispatch_receipt_id"] ?? answer.objectValue?["dispatch_receipt_id"])?.stringValue,
                    value: value, source: source, stamp: stamp, bytes: bytes, masked: hidden, scope: scope))
                state.bytes += bytes
                return note
            }
        }
    }

    func available(turn: Turn, surface: String) -> [String: Observation]? {
        guard let scope = Scope(turn, surface: surface) else { return nil }
        return state.withLock { state in
            Dictionary(uniqueKeysWithValues: state.kept.filter { $0.scope == scope }.map { ($0.name, $0) })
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

        fileprivate func deliver(_ receipt: JSONValue, turn: Turn) -> JSONValue {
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
            return .object(fields)
        }

        static var unavailable: JSONValue {
            .object(["status": .string("refused"), "effects": .string("none"), "reason": .string("observation_unavailable"),
                "detail": .string("This observation is unavailable in this script. Call its source only if you want a fresh read.")])
        }
    }
}
