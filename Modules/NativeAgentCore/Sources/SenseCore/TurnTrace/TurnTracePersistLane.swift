import Synchronization
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `TurnTracePersistLane.swift` | The one trace writer and reader of the record's details; terminal and dispatch notices, checked dispatch coverage; the agent's done verbs and how often each was done (`Deed`) |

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
        noteDeed(event, seq: seq)
        postCompletionIfNeeded(event, seq: seq)
        return true
    }

    @concurrent public func appendBatch(_ events: [TurnTraceEvent]) async throws {
        guard !events.isEmpty else { return }
        let written = try await writeDetails(events.map { try $0.detail() }, durable: events.contains { TurnTraceEvent.isTerminalKind($0.kind) })
        for (event, seq) in zip(events, written) {
            guard let seq else { continue }
            feed(event, seq: seq)
            noteDeed(event, seq: seq)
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

    package static func coveredDispatches(_ events: [TurnTraceEvent]) -> [(Int64, TurnTraceEvent)]? {
        let dispatches = events.filter { $0.kind == "tool.dispatch" && $0.payload.objectValue?["dispatchCoverage"] != nil }
        let closed = events.filter { $0.kind == "tool.dispatch.closed" }
        guard closed.count == 1, let end = closed.first, let seal = end.payload.objectValue?["dispatchCoverage"]?.objectValue,
              let life = seal["life"]?.nonblankString, seal["ordinal"]?.integerValue == Int64(dispatches.count) else { return nil }
        let ordered = dispatches.compactMap { event -> (Int64, TurnTraceEvent)? in
            guard event.turnId == end.turnId, let mark = event.payload.objectValue?["dispatchCoverage"]?.objectValue,
                  mark["life"] == .string(life), let ordinal = mark["ordinal"]?.integerValue else { return nil }
            return (ordinal, event)
        }.sorted { $0.0 < $1.0 }
        guard ordered.count == dispatches.count,
              ordered.enumerated().allSatisfy({ $0.element.0 == Int64(exactly: $0.offset) }) else { return nil }
        return ordered
    }

    package struct Deed {
        package struct Key: Hashable {
            let turn: String
            let id: String
        }

        package let key: Key
        package let parent: Key?
        package let action: String
        package let wrapper: Bool
        package let succeeded: Bool
        let authored: Bool

        package init?(turn: String, fields: [String: JSONValue]) {
            guard !turn.isEmpty, turn != "unknown", fields["automaticOrigin"] == nil,
                  let receipt = fields["receipt"]?.objectValue, let id = receipt["id"]?.nonblankString,
                  let action = receipt["action"]?.trimmedString else { return nil }
            key = Key(turn: turn, id: id)
            self.action = action
            if let raw = fields["parentId"] {
                guard let parentID = raw.nonblankString, parentID != id else { return nil }
                parent = Key(turn: turn, id: parentID)
            } else { parent = nil }
            let keys = fields["argKeys"]?.arrayValue
            let wrapper = parent == nil && fields["name"] == .string("app") && action == "app"
                && (keys?.contains(.string("actions")) == true || keys?.contains(.string("script")) == true)
            self.wrapper = wrapper
            let result = receipt["resultReceipt"]?.objectValue
            let run = result?["result"]?.objectValue?["ability_run"]?.objectValue
            let namedPart = action != "ability.resume" && run?["id"]?.nonblankString != nil && run?["version"]?.nonblankString != nil
            authored = fields["name"] == .string("app") && (namedPart || (action.hasPrefix("authored.") && action != "authored."))
            let hasResult = parent == nil || result != nil
            succeeded = hasResult && fields["phase"] == .string("end") && fields["status"] == .string("ok")
                && receipt["model"]?.nonblankString != nil
                && receipt["status"] == .string("ok") && receipt["resultClass"] == .string("succeeded")
                && receipt["preview"] == .bool(false) && result?["preview"] != .bool(true) && result?["_truncated"] != .bool(true)
                && result?["execution"] != .string("not_run") && result?["execution"] != .string("preview")
                && result?["status"] != .string("partial") && result?["status"] != .string("unknown")
                && result?["effects"] != .string("partial") && result?["effects"] != .string("unknown")
                && (!wrapper || result?["status"] == .string("ok"))
        }

        package func included(in wrappers: Set<Key>) -> Bool {
            parent.map { wrappers.contains($0) } ?? true
        }

        static func query(doing action: String? = nil, nested: Bool = false) throws -> ExperienceStore.DetailQuery {
            var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch"])
            query.dispatchAction = action
            let holding: [String: JSONValue] = ["$.payload.phase": .string("end"), "$.payload.status": .string("ok"),
                "$.payload.receipt.resultClass": .string("succeeded"), "$.payload.receipt.preview": .bool(false)]
            query.holding = try holding.mapValues { try $0.serialize(pretty: false) }
            query.lacking = ["$.payload.automaticOrigin"]
            if action != nil, !nested { query.lacking.append("$.payload.parentId") }
            query.bearing = ["$.payload.receipt.model"]
            return query
        }
    }

    public func doneVerbs() throws -> Set<String> {
        let key = resolvedDataRoot().standardizedFileURL.path
        let snapshot = Self.done.withLock { $0[key] ?? Done() }
        if snapshot.read && snapshot.pending.isEmpty { return snapshot.verbs }
        var query = try Deed.query()
        if snapshot.read { query.subjects = Array(snapshot.pending.keys) }
        var recorded = Set<String>(), wrappers = Set<Deed.Key>(), children: [Deed] = [], uses: [String: Int] = [:]
        try store.readDispatchReceipts(query) { turn, fields in
            guard let deed = Deed(turn: turn, fields: fields), deed.succeeded else { return }
            if !snapshot.read, !deed.wrapper, deed.action != "app" { uses[deed.action, default: 0] += 1 }
            if deed.parent == nil {
                recorded.insert(deed.action)
                if deed.wrapper { wrappers.insert(deed.key) }
            } else if deed.authored { children.append(deed) }
        }
        for child in children where child.included(in: wrappers) { recorded.insert(child.action) }
        return Self.done.withLock { state in
            var known = state[key] ?? Done()
            known.verbs.formUnion(recorded)
            for (turn, seq) in snapshot.pending where known.pending[turn] == seq { known.pending[turn] = nil }
            if !snapshot.read { known.uses = uses }
            known.read = true
            state[key] = known
            return known.verbs
        }
    }

    public func doneUses() throws -> [String: Int] {
        _ = try doneVerbs()
        return Self.done.withLock { $0[resolvedDataRoot().standardizedFileURL.path]?.uses ?? [:] }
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

    private func noteDeed(_ event: TurnTraceEvent, seq: Int64) {
        guard event.kind == "tool.dispatch", let fields = event.payload.objectValue,
              let deed = Deed(turn: event.turnId, fields: fields), deed.succeeded,
              deed.parent == nil || deed.authored else { return }
        let key = resolvedDataRoot().standardizedFileURL.path
        Self.done.withLock { state in
            if deed.parent == nil { _ = state[key, default: Done()].verbs.insert(deed.action) }
            if deed.wrapper || deed.parent != nil { state[key, default: Done()].pending[event.turnId] = seq }
        }
    }

    private struct Done: Sendable {
        var read = false
        var verbs: Set<String> = []
        var uses: [String: Int] = [:]
        var pending: [String: Int64] = [:]
    }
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
        let seq = try await store.noteGuarded(detail, durable: true) { existing in
            let events = existing.compactMap(TurnTraceEvent.init(detail:))
            if terminal {
                guard events.count == existing.count, events.allSatisfy({ $0.turnId == event.turnId }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if !(try events.compactMap { try $0.checkedTerminalVerdict() }).isEmpty { return true }
            }
            return try already(events)
        }
        guard let seq else { return false }
        noteDeed(event, seq: seq)
        postCompletionIfNeeded(event, seq: seq)
        return true
    }

    public func events(_ query: ExperienceStore.DetailQuery) async throws -> TraceRead {
        var query = query
        query.sources = [Self.source]
        let details = try await store.details(query)
        let events = details.compactMap(TurnTraceEvent.init(detail:))
        return TraceRead(events: events, unreadable: details.count - events.count, lastSeq: details.map(\.seq).max())
    }

    package func isSecondCompletion(_ row: PersistedRow) async throws -> Bool {
        let query = ExperienceStore.DetailQuery(sources: [Self.source], subjects: [row.turnID],
            kinds: Array(TurnTraceEvent.terminalKinds) + ["tool.dispatch.closed"])
        return try await store.sameDetailWindow(query, count: 2, lastSeq: row.seq)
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
            let localCompletion = fields?["status"] == .string("completed") && fields?["providerRoundCount"] == .int(0)
            NotificationCenter.default.post(TerminalPersisted(row: row, completedWithoutProvider: localCompletion))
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
        package let completedWithoutProvider: Bool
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
        var fields = row.objectValue ?? [:]
        fields["actAccount"] = actAccount
        var data = try JSONValue.object(fields).serializedData(pretty: false)
        if actAccount != nil, data.count > ExperienceStore.maxRowBytes {
            fields["actAccount"] = .object(["unavailable": .string("The complete account exceeds the detail store's row size."),
                                             "rowBytes": .int(Int64(data.count))])
            data = try JSONValue.object(fields).serializedData(pretty: false)
        }
        return ExperienceStore.Detail(source: TurnTracePersistLane.source, at: ts, subject: turnId == "unknown" ? "" : turnId, kind: kind,
                                      row: data, once: once)
    }

    var row: JSONValue {
        .object(Self.ordinaryEnvelope(payload: payload, turnId: turnId, ts: ts, kind: kind, sessionId: sessionId, surface: surface,
                                      destinationId: destinationId, threadId: threadId).merging(diagnostic) { _, receipt in receipt })
    }

    init?(detail: ExperienceStore.Detail) {
        guard let row = try? JSONValue.parse(detail.row), row.objectValue?["kind"] == .string(detail.kind) else { return nil }
        self.init(persistedJSONRow: row, physicalByteCount: detail.row.count + 1, at: detail.at)
        actAccount = row.objectValue?["actAccount"]
    }
}
