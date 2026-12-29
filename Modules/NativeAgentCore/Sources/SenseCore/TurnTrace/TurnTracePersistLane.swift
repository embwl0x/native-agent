import Synchronization
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `TurnTracePersistLane.swift` | The one trace writer and reader of the record's details; terminal notices; the verbs the agent comes back to and how often each was done (`Deed`) |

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
    package static let source = "trace"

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

    @concurrent func appendBatch(_ events: [TurnTraceEvent], with joined: [ExperienceStore.Detail]) async throws {
        let written = try await writeDetails(events.map { try $0.detail() } + joined, durable: events.contains { TurnTraceEvent.isTerminalKind($0.kind) })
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

        static func query(doing action: String, nested: Bool = false) throws -> ExperienceStore.DetailQuery {
            var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], kinds: ["tool.dispatch"])
            query.dispatchAction = action
            let holding: [String: JSONValue] = ["$.payload.phase": .string("end"), "$.payload.status": .string("ok"),
                "$.payload.receipt.resultClass": .string("succeeded"), "$.payload.receipt.preview": .bool(false)]
            query.holding = try holding.mapValues { try $0.serialize(pretty: false) }
            query.lacking = ["$.payload.automaticOrigin"]
            if !nested { query.lacking.append("$.payload.parentId") }
            query.bearing = ["$.payload.receipt.model"]
            return query
        }
    }

    public func doneVerbs() throws -> Set<String> {
        let key = resolvedDataRoot().standardizedFileURL.path
        let snapshot = Self.done.withLock { $0[key] ?? Done() }
        if snapshot.read && snapshot.pending.isEmpty { return snapshot.habits }
        var recorded: [String: Set<Int>] = [:], wrappers = Set<Deed.Key>(), children: [(deed: Deed, day: Int)] = [], uses: [String: Int] = [:]
        try store.readDeeds(of: snapshot.read ? Array(snapshot.pending.keys) : nil) { turn, at, fields in
            guard let deed = Deed(turn: turn, fields: fields), deed.succeeded else { return }
            if !snapshot.read, !deed.wrapper, deed.action != "app" { uses[deed.action, default: 0] += 1 }
            if deed.parent == nil {
                recorded[deed.action, default: []].insert(Done.day(at))
                if deed.wrapper { wrappers.insert(deed.key) }
            } else { children.append((deed, Done.day(at))) }
        }
        for child in children where child.deed.included(in: wrappers) { recorded[child.deed.action, default: []].insert(child.day) }
        return Self.done.withLock { state in
            var known = state[key] ?? Done()
            known.days.merge(recorded) { $0.union($1) }
            for (turn, seq) in snapshot.pending where known.pending[turn] == seq { known.pending[turn] = nil }
            if !snapshot.read { known.uses = uses }
            known.read = true
            state[key] = known
            return known.habits
        }
    }

    public func doneUses() throws -> [String: Int] {
        _ = try doneVerbs()
        return Self.done.withLock { $0[resolvedDataRoot().standardizedFileURL.path]?.uses ?? [:] }
    }

    private func noteDeed(_ event: TurnTraceEvent, seq: Int64) {
        guard event.kind == "tool.dispatch", let fields = event.payload.objectValue,
              let deed = Deed(turn: event.turnId, fields: fields), deed.succeeded else { return }
        let key = resolvedDataRoot().standardizedFileURL.path
        Self.done.withLock { state in
            if deed.parent == nil { _ = state[key, default: Done()].days[deed.action, default: []].insert(Done.day(event.ts)) }
            if deed.wrapper || deed.parent != nil { state[key, default: Done()].pending[event.turnId] = seq }
        }
    }

    private struct Done: Sendable {
        var read = false
        var days: [String: Set<Int>] = [:]
        var habits: Set<String> { Set(days.lazy.filter { $0.value.count >= 3 }.map(\.key)) }
        var uses: [String: Int] = [:]
        var pending: [String: Int64] = [:]

        static func day(_ at: Date) -> Int { Int((at.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: at))) / 86_400) }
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

    package struct TraceExpired: LocalizedError {
        package var errorDescription: String? { "What this turn did is no longer in the record, so it is not finished again." }
    }

    private static func terminals(_ next: ExperienceStore.NextDetail, turnID: String) throws
        -> (verdicts: [TurnTraceEvent.TerminalVerdict], hasTrace: Bool) {
        var verdicts: [TurnTraceEvent.TerminalVerdict] = [], hasTrace = false
        while let detail = try next() {
            hasTrace = true
            guard let row = try? JSONValue.parse(detail.row), let identity = TurnTraceEvent.identity(row),
                  identity.kind == detail.kind, TurnTraceEvent.boundEnvelopeString(identity.turn) == turnID else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard TurnTraceEvent.isTerminalKind(TurnTraceEvent.boundEnvelopeString(identity.kind)) else { continue }
            guard let event = TurnTraceEvent(persistedJSONRow: row, physicalByteCount: detail.row.count + 1, at: detail.at) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if let verdict = try event.checkedTerminalVerdict() { verdicts.append(verdict) }
        }
        return (verdicts, hasTrace)
    }

    @concurrent package func terminalEvidence(forTurn turnID: String, acceptedAt: Date?) async throws
        -> (hasTerminal: Bool, hasReplyTerminal: Bool, confirmsCheckpointProse: Bool, hasTrace: Bool, state: TurnTraceEvent.TerminalState?) {
        let (terminals, hasTrace) = try store.readRecorded { db in
            try ExperienceStore.withDetails(db, subject: turnID, source: Self.source, historical: true) {
                try Self.terminals($0, turnID: turnID)
            }
        }
        if terminals.isEmpty, let acceptedAt, !hasTrace || Date().timeIntervalSince(acceptedAt) >= ExperienceStore.detailHorizon {
            throw TraceExpired()
        }
        return (!terminals.isEmpty, terminals.contains(where: \.isReply),
            terminals.contains(where: \.confirmsCheckpointProse), hasTrace, terminals.first?.state)
    }

    @discardableResult
    @concurrent public func appendGuarded(_ event: TurnTraceEvent,
        unless already: (@Sendable ([TurnTraceEvent]) throws -> Bool)? = nil) async throws -> Bool {
        let terminal = TurnTraceEvent.isTerminalKind(event.kind)
        if terminal, try event.checkedTerminalVerdict() == nil { throw CocoaError(.fileWriteUnknown) }
        let detail = try event.detail()
        let seq = try await store.noteGuarded(detail, durable: true) { next in
            guard let already else {
                return terminal ? try !Self.terminals(next, turnID: event.turnId).verdicts.isEmpty : false
            }
            var events: [TurnTraceEvent] = []
            while let detail = try next() {
                if let prior = TurnTraceEvent(detail: detail) { events.append(prior) }
                else if terminal { throw CocoaError(.fileReadCorruptFile) }
            }
            if terminal {
                guard events.allSatisfy({ $0.turnId == event.turnId }) else {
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

    package static let sheetsShown = "context.sheets.shown"

    static func needsSight(_ value: JSONValue) -> Bool {
        guard let row = value.objectValue else { return false }
        return row["pictureSheet"] != nil || row["steps"]?.arrayValue?.contains(where: needsSight) == true
    }

    static func witnessed(_ value: JSONValue, shown: Set<String>) -> JSONValue {
        guard var row = value.objectValue else { return value }
        if let sheet = row.removeValue(forKey: "pictureSheet"), sheet.stringValue.map(shown.contains) != true { row["about"] = nil }
        if let steps = row["steps"]?.arrayValue { row["steps"] = .array(steps.map { witnessed($0, shown: shown) }) }
        return .object(row)
    }

    public func events(_ query: ExperienceStore.DetailQuery) async throws -> TraceRead {
        var query = query
        query.sources = [Self.source]
        let details = try await store.details(query)
        let events = details.compactMap(TurnTraceEvent.init(detail:))
        return TraceRead(events: events, unreadable: details.count - events.count, lastSeq: query.newestFirst ? details.first?.seq : details.last?.seq)
    }

    private func postCompletionIfNeeded(_ event: TurnTraceEvent, seq: Int64) {
        let terminal = TurnTraceEvent.isTerminalKind(event.kind)
        let contextChanged = terminal || event.kind == "turn.accepted" || event.kind == "context.snapshot"
        guard contextChanged else { return }
        if case .object(let payload) = event.payload,
           case .string("terminal_reconciliation")? = payload["observedBy"] {
            return
        }
        if let sessionID = event.sessionId {
            NotificationCenter.default.post(ContextEvidencePersisted(dataRoot: resolvedDataRoot().standardizedFileURL, sessionID: sessionID))
        }
        guard terminal else { return }
        let fields = event.payload.objectValue
        let row = PersistedRow(turnID: event.turnId, kind: event.kind, seq: seq, sessionID: event.sessionId,
                               surface: event.surface, part: fields?["part"]?.stringValue, agent: fields?["steered_by"]?.stringValue)
        let localCompletion = fields?["status"] == .string("completed") && fields?["providerRoundCount"] == .int(0)
        NotificationCenter.default.post(TerminalPersisted(row: row, completedWithoutProvider: localCompletion))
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
        fields["planReading"] = planReading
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
