import Synchronization
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `TurnTracePersistLane.swift` | The one trace writer and reader of the record's details; terminal and dispatch notices; the agent's done verbs (`Deed`) |

public struct TurnTracePersistLane: Sendable {
    public func resolvedDataRoot() -> URL {
        if let raw = ProcessInfo.processInfo.environment["NATIVE_AGENT_TURN_TRACE_ROOT"], !raw.isEmpty {
            return literalFileURL(raw)
        }
        return dataRootOverride ?? defaultDataRoot()
    }

    let dataRootOverride: URL?
    public init(dataRootOverride: URL? = nil) {
        self.dataRootOverride = dataRootOverride
    }

    var store: ExperienceStore { ExperienceStore.at(resolvedDataRoot()) }
    static let source = "trace"

    public func append(_ event: TurnTraceEvent) async {
        do { try await appendChecked(event) }
        catch { ModuleLog(category: "TurnTracePersistLane")("append failed (\(event.kind), turn \(event.turnId)): \(error)", level: .error) }
    }

    package func previewRead(_ action: String, execution: String, status: JSONValue?, surface: String, turn: Turn) async {
        guard case .program(let program) = turn.doorPreview, ["executed", "attempted"].contains(execution) else { return }
        let event = TurnTraceEvent(turnId: turn.id, kind: "tool.preview_read", sessionId: turn.verifiedSessionID ?? turn.session,
            surface: surface, payload: .object(["action": .string(action), "execution": .string(execution),
                "preview": .bool(true), "program": .string(program), "status": status ?? .null]), turn: turn)
        await settle { await self.append(event) }
    }

    @discardableResult
    @concurrent public func appendChecked(_ event: TurnTraceEvent, transitionId: String? = nil, durable: Bool = false) async throws -> Bool {
        let written = try await writeDetails([try event.detail(once: transitionId.map { "transition:" + $0 })],
                                             durable: durable || TurnTraceEvent.isTerminalKind(event.kind))
        guard let seq = written.first ?? nil else { return false }
        feed(event, seq: seq)
        noteDeed(event)
        postCompletionIfNeeded(event, seq: seq)
        return true
    }

    @concurrent public func appendBatch(_ events: [TurnTraceEvent]) async throws {
        guard !events.isEmpty else { return }
        let written = try await writeDetails(events.map { try $0.detail() }, durable: events.contains { TurnTraceEvent.isTerminalKind($0.kind) })
        for (event, seq) in zip(events, written) {
            guard let seq else { continue }
            feed(event, seq: seq)
            noteDeed(event)
            postCompletionIfNeeded(event, seq: seq)
        }
    }

    private func writeDetails(_ details: [ExperienceStore.Detail], durable: Bool) async throws -> [Int64?] {
        try await store.note(details, durable: durable)
    }

    public func newestSuccessfulDispatch() async throws -> (id: String, at: Date)? {
        let key = resolvedDataRoot().standardizedFileURL.path
        if let known = Self.receipts.withLock({ $0[key] }) { return known.value?.receipt }
        var newest: SuccessfulDispatch?
        var before: Int64?
        while newest == nil {
            let page = try await store.details(.init(sources: [Self.source], kinds: [Self.dispatchKind], before: before, limit: 128,
                                                     newestFirst: true))
            for detail in page {
                guard let event = TurnTraceEvent(detail: detail) else {
                    throw PersistenceCoreError.ioFailure("Dispatch receipt \(detail.seq) is unreadable; the newest successful one cannot be known.")
                }
                if let found = Self.success(event, seq: detail.seq) { newest = found; break }
            }
            guard page.count == 128, let last = page.last?.seq else { break }
            before = last
        }
        let read = newest
        return Self.receipts.withLock { state in
            let fed = state[key]?.value
            let kept = [read, fed].compactMap { $0 }.max { $0.seq < $1.seq }
            state[key] = Known(value: kept)
            return kept?.receipt
        }
    }

    private enum Deed {
        static let action = "$.payload.receipt.action"
        static let holding: [String: JSONValue] = ["$.payload.phase": .string("end"), "$.payload.status": .string("ok"),
                                                   "$.payload.receipt.resultClass": .string("succeeded"), "$.payload.receipt.preview": .bool(false)]
        static let lacking = ["$.payload.parentId", "$.payload.automaticOrigin"]
        static let bearing = ["$.payload.receipt.model"]

        static func query(doing done: String? = nil) throws -> ExperienceStore.DetailQuery {
            var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch"])
            query.dispatchAction = done
            query.holding = try holding.mapValues { try $0.serialize(pretty: false) }
            (query.lacking, query.bearing) = (lacking, bearing)
            return query
        }

        static func doneVerb(in row: JSONValue) -> String? {
            func at(_ path: String) -> JSONValue? {
                path.split(separator: ".").dropFirst().reduce(Optional(row)) { value, key in value?.objectValue?[String(key)] }
            }
            guard case .string(let done)? = at(action), holding.allSatisfy({ at($0.key) == $0.value }), lacking.allSatisfy({ at($0) == nil }),
                  bearing.allSatisfy({ if case .string? = at($0) { true } else { false } }) else { return nil }
            return done
        }
    }

    public func doneVerbs() throws -> Set<String> {
        let key = resolvedDataRoot().standardizedFileURL.path
        if let known = Self.done.withLock({ state in state[key].flatMap { $0.read ? $0.verbs : nil } }) { return known }
        let recorded = try store.recordedDetailValues(try Deed.query(), at: Deed.action)
        return Self.done.withLock { state in
            var known = state[key] ?? Done()
            known.verbs.formUnion(recorded)
            known.read = true
            state[key] = known
            return known.verbs
        }
    }

    @concurrent public func gaveBack(action: String, inAScript: @Sendable (JSONValue) -> JSONValue) async throws -> [JSONValue] {
        guard try doneVerbs().contains(action) else { return [] }
        var query = try Deed.query(doing: action)
        (query.limit, query.newestFirst) = (48, true)
        var shapes: [(with: [String], shape: JSONValue, script: JSONValue, from: Int)] = []
        for detail in try await store.details(query) {
            let payload = try JSONValue.parse(detail.row).objectValue?["payload"]?.objectValue
            guard let call = payload?["args"]?.stringValue.flatMap({ try? JSONValue.parse(Data($0.utf8)) })?.objectValue,
                  let result = payload?["result"]?.stringValue.flatMap({ try? JSONValue.parse(Data($0.utf8)) }),
                  result.objectValue?["result_handle"] == nil, result.objectValue?["full_result_retained"] == nil else { continue }
            let with = call["args"]?.objectValue?.keys.sorted() ?? []
            let (shape, script) = (Self.skeleton(result), Self.skeleton(inAScript(result)))
            if let at = shapes.firstIndex(where: { $0.with == with }) {
                let had = shapes[at]
                shapes[at] = (with, Self.merged(had.shape, shape), Self.merged(had.script, script), had.from + 1)
            } else if shapes.count < 3 { shapes.append((with, shape, script, 1)) }
        }
        return shapes.map { gave in
            var fields: [String: JSONValue] = ["with": .array(gave.with.map(JSONValue.string)), "shape": gave.shape, "from_calls": .int(Int64(gave.from))]
            if gave.script != gave.shape { fields["in_a_script"] = gave.script }
            return .object(fields)
        }
    }

    private static func merged(_ a: JSONValue, _ b: JSONValue) -> JSONValue {
        switch (a, b) {
        case (.object(let x), .object(let y)):
            var out: [String: JSONValue] = [:]
            for key in Set(x.keys.map(plain)).union(y.keys.map(plain)) {
                let (l, r) = (x[key] ?? x[key + "?"], y[key] ?? y[key + "?"])
                let both = x[key] != nil && y[key] != nil
                out[both ? key : key + "?"] = l.flatMap { l in r.map { merged(l, $0) } } ?? l ?? r
            }
            return .object(out)
        case (.array(let x), .array(let y)):
            return .array(x.first.flatMap { l in y.first.map { [merged(l, $0)] } } ?? (x.isEmpty ? y : x))
        case (.string(let x), .string(let y)):
            return .string(Set(x.split(separator: "|") + y.split(separator: "|")).sorted().joined(separator: "|"))
        default: return a == b ? a : .string("mixed")
        }
    }
    private static func plain(_ key: String) -> String { key.hasSuffix("?") ? String(key.dropLast()) : key }

    private static func skeleton(_ value: JSONValue, depth: Int = 0) -> JSONValue {
        switch value {
        case .object(let fields):
            guard depth < 4 else { return .string("object") }
            let kept = fields.filter { !$0.key.hasPrefix("__") }.sorted { $0.key < $1.key }
            var shape = Dictionary(uniqueKeysWithValues: kept.prefix(40).map { ($0.key, skeleton($0.value, depth: depth + 1)) })
            if kept.count > 40 { shape["…"] = .string("more") }
            return .object(shape)
        case .array(let items):
            guard depth < 4 else { return .string("array") }
            return .array(items.first.map { [skeleton($0, depth: depth + 1)] } ?? [])
        case .string: return .string("string")
        case .int, .double: return .string("number")
        case .bool: return .string("bool")
        case .null: return .string("null")
        }
    }

    private func noteDeed(_ event: TurnTraceEvent) {
        guard event.kind == "tool.dispatch", let verb = Deed.doneVerb(in: event.row) else { return }
        let key = resolvedDataRoot().standardizedFileURL.path
        Self.done.withLock { _ = $0[key, default: Done()].verbs.insert(verb) }
    }

    private struct Done: Sendable { var read = false; var verbs: Set<String> = [] }
    private static let done = Mutex<[String: Done]>([:])

    private struct SuccessfulDispatch: Sendable {
        let seq: Int64
        let receipt: (id: String, at: Date)
    }
    private struct Known: Sendable { let value: SuccessfulDispatch? }
    private static let receipts = Mutex<[String: Known]>([:])
    private static let dispatchKind = "dispatch"

    private static func success(_ event: TurnTraceEvent, seq: Int64) -> SuccessfulDispatch? {
        guard event.kind == dispatchKind, event.diagnostic["status"] == .string("ok"), case .string(let id)? = event.diagnostic["id"],
              case .string(let raw)? = event.diagnostic["createdAt"], let at = TurnTraceEvent.parseISO8601(raw) else { return nil }
        return SuccessfulDispatch(seq: seq, receipt: (id, at))
    }

    private func feed(_ event: TurnTraceEvent, seq: Int64) {
        guard let found = Self.success(event, seq: seq) else { return }
        let key = resolvedDataRoot().standardizedFileURL.path
        Self.receipts.withLock { state in
            if let current = state[key]?.value, current.seq >= found.seq { return }
            state[key] = Known(value: found)
        }
    }

    package func terminalEvidence(forTurn turnID: String, acceptedAt: Date?) async throws
        -> (hasTerminal: Bool, hasReplyTerminal: Bool, confirmsCheckpointProse: Bool, hasTrace: Bool, state: TurnTraceEvent.TerminalState?) {
        let details = try await store.recordedDetails(.init(sources: [Self.source], subjects: [turnID])).items
        let events = details.compactMap(TurnTraceEvent.init(detail:))
        guard events.count == details.count, events.allSatisfy({ $0.turnId == turnID }) else { throw CocoaError(.fileReadCorruptFile) }
        let terminals = try events.compactMap { try $0.checkedTerminalVerdict() }
        if terminals.isEmpty, let acceptedAt, events.isEmpty || Date().timeIntervalSince(acceptedAt) >= ExperienceStore.detailHorizon {
            throw PersistenceCoreError.ioFailure("Retained trace coverage for this checkpoint is unavailable; its terminal state cannot be confirmed.")
        }
        return (!terminals.isEmpty, terminals.contains(where: \.isReply),
            terminals.contains(where: \.confirmsCheckpointProse), !events.isEmpty, terminals.first?.state)
    }

    @discardableResult
    @concurrent public func appendGuarded(_ event: TurnTraceEvent,
        unless already: @escaping @Sendable ([TurnTraceEvent]) throws -> Bool = { _ in false }) async throws -> Bool {
        let terminal = TurnTraceEvent.isTerminalKind(event.kind)
        if terminal, try event.checkedTerminalVerdict() == nil { throw CocoaError(.fileWriteUnknown) }
        let detail = try event.detail()
        let wrote = try await store.note(detail, durable: true) { existing in
            let events = existing.compactMap(TurnTraceEvent.init(detail:))
            if terminal {
                guard events.count == existing.count, events.allSatisfy({ $0.turnId == event.turnId }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if !(try events.compactMap { try $0.checkedTerminalVerdict() }).isEmpty { return true }
            }
            return try already(events)
        }
        if wrote, let seq = try await store.details(.init(sources: [Self.source], subjects: [detail.subject], kinds: [detail.kind], limit: 1,
                                                          newestFirst: true)).first?.seq {
            postCompletionIfNeeded(event, seq: seq)
        }
        return wrote
    }

    public func events(_ query: ExperienceStore.DetailQuery) async throws -> TraceRead {
        var query = query
        query.sources = [Self.source]
        let details = try await store.details(query)
        let events = details.compactMap(TurnTraceEvent.init(detail:))
        return TraceRead(events: events, unreadable: details.count - events.count, lastSeq: details.map(\.seq).max())
    }

    private func postCompletionIfNeeded(_ event: TurnTraceEvent, seq: Int64) {
        let terminal = TurnTraceEvent.isTerminalKind(event.kind)
        let contextChanged = terminal || event.kind == "turn.accepted" || event.kind == "context.snapshot"
        guard contextChanged || event.kind == "tool.dispatch.closed" else { return }
        if case .object(let payload) = event.payload,
           case .string("terminal_reconciliation")? = payload["observedBy"] {
            return
        }
        if contextChanged, let sessionID = event.sessionId {
            NotificationCenter.default.post(ContextEvidencePersisted(dataRoot: resolvedDataRoot().standardizedFileURL, sessionID: sessionID))
        }
        guard terminal || event.kind == "tool.dispatch.closed" else { return }
        let fields = event.payload.objectValue
        let row = PersistedRow(turnID: event.turnId, kind: event.kind, seq: seq, sessionID: event.sessionId,
                               surface: event.surface, part: fields?["part"]?.stringValue, agent: fields?["steered_by"]?.stringValue)
        if event.kind == "tool.dispatch.closed" {
            NotificationCenter.default.post(DispatchClosed(row: row))
        } else {
            NotificationCenter.default.post(TerminalPersisted(row: row))
        }
    }

    public struct PersistedRow: Sendable {
        public let turnID: String
        public let kind: String
        public let seq: Int64
        public let sessionID: String?
        public let surface: String?
        public let part: String?
        public let agent: String?
    }

    public struct DispatchClosed: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        public let row: PersistedRow
    }

    public struct TerminalPersisted: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        public let row: PersistedRow
    }

    package struct ContextEvidencePersisted: NotificationCenter.AsyncMessage {
        package typealias Subject = NSObject
        package let dataRoot: URL
        package let sessionID: String
    }

    package static func dayString(from date: Date) -> String {
        NativeTimestampFormat.calendarDay(date)
    }

    package static var dayCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }
}

public struct TraceRead: Sendable {
    public let events: [TurnTraceEvent]
    public let unreadable: Int
    public let lastSeq: Int64?
    public var isClean: Bool { unreadable == 0 }
}

extension TurnTraceEvent {
    func detail(once: String? = nil) throws -> ExperienceStore.Detail {
        ExperienceStore.Detail(source: TurnTracePersistLane.source, at: ts, subject: turnId == "unknown" ? "" : turnId, kind: kind,
                               row: try row.serializedData(pretty: false), once: once)
    }

    var row: JSONValue {
        .object(Self.ordinaryEnvelope(payload: payload, turnId: turnId, ts: ts, kind: kind, sessionId: sessionId, surface: surface,
                                      destinationId: destinationId, threadId: threadId).merging(diagnostic) { _, receipt in receipt })
    }

    init?(detail: ExperienceStore.Detail) {
        guard let row = try? JSONValue.parse(detail.row), row.objectValue?["kind"] == .string(detail.kind) else { return nil }
        self.init(persistedJSONRow: row, physicalByteCount: detail.row.count + 1, at: detail.at)
    }
}
