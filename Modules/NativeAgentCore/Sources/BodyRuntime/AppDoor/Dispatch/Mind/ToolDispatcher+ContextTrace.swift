import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import ProviderRouting
import MacNerves
// Blueprint: | `ToolDispatcher+ContextTrace.swift` | Shared scope resolution for events, receipts and kept calls, whole streamed reads for code and page access checks |


extension ToolDispatcher {
    func impl_context_lookup(args: ContextLookupArgs) async throws -> JSONValue {
        if let type = args.type, type != "lookup_feature_surface" {
            throw AutonomyGateError.toolDenied(reason: "capabilities.lookup type must be lookup_feature_surface.")
        }
        return try await ContextClient().lookup(query: args.query ?? "").answer(status: "ok")
    }

    func impl_scratchpad_read(args: ScratchpadReadArgs, reach: Reach) async throws -> JSONValue {
        let sessionID = (args.sessionID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionID.isEmpty else {
            throw AutonomyGateError.toolDenied(reason: "scratchpad_read requires session_id")
        }
        guard NativeAgentChatSessionID.isSafePathComponent(sessionID) else {
            throw AutonomyGateError.toolDenied(reason: "scratchpad_read invalid session_id")
        }

        let raw = try await ChatSessionScratch.read(dataRoot: dataRoot, sessionID: sessionID)
        guard case .object(let scratch) = raw else {
            return try ScratchpadReading(sessionID: sessionID, found: false, keys: [], entries: [:]).answer(status: "ok")
        }

        if let key = args.key?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            return try ScratchpadReading(sessionID: sessionID, found: scratch[key] != nil, key: key, value: scratch[key]).answer(status: "ok")
        }

        let keys = Array(scratch.keys.sorted().prefix(reach.rows(nil, usual: 50, most: 50)))
        let kept = Set(keys)
        return try ScratchpadReading(sessionID: sessionID, found: !scratch.isEmpty, keys: keys, entries: scratch.filter { kept.contains($0.key) },
            truncated: scratch.count > keys.count).answer(status: "ok")
    }

    func traceEvents(turn: Turn, invocation: ChatToolInvocation, filters: TraceFilters) async throws -> JSONValue {
        try await tracePage(TraceSummaryCall(turn: turn, invocation: invocation, filters: filters, receiptView: false), as: TraceEntry.self)
    }

    func traceReceipts(turn: Turn, invocation: ChatToolInvocation, filters: TraceFilters) async throws -> JSONValue {
        try await tracePage(TraceSummaryCall(turn: turn, invocation: invocation, filters: filters, receiptView: true), as: TraceReceipt.self)
    }

    func traceUsage(turn: Turn, args: TraceUsageArgs) async throws -> JSONValue {
        try TraceFilters.requireGlobalRead("trace.usage", turn: turn)
        let filters = args.filters, until = try filters.cutoff(Date()) ?? Date()
        let turnID = try filters.text("turn_id")
        let from = try filters.start() ?? (turnID == nil ? Calendar.current.startOfDay(for: until) : Date.distantPast)
        guard from <= until else {
            throw AutonomyGateError.toolDenied(reason: "since must be no later than \(filters.before == nil ? "now" : "before").")
        }
        let limit = turn.reach.rows(filters.limit, usual: 10, most: 50)
        let (status, usage) = try await TurnTraceRecentReader(dataRootOverride: dataRoot).usage(
            since: from, now: until, by: args.by, turn: turnID,
            limit: filters.limit != nil || args.by == "turn" ? limit : nil, session: try filters.session(turn: turn, ownWhenOmitted: false))
        try TraceFilters.requireGlobalRead("trace.usage", turn: turn)
        return try usage.answer(status: status)
    }

    private func tracePage<Row: TraceTold>(_ call: TraceSummaryCall, as row: Row.Type) async throws -> JSONValue {
        if let refused = try traceFilters(call) { return refused }
        let turn = call.turn
        var rows: TraceRows?
        do {
            if !turn.untrustedSteering {
                rows = try await readTraceRows(call)
            }
            if rows == nil || turn.untrustedSteering {
                guard let session = ChatToolSessionInjection.currentSession(turn: turn),
                      call.normalizedSessionFilter == nil || call.normalizedSessionFilter == session else {
                    throw AutonomyGateError.toolDenied(reason: "This trace read requires the calling conversation. Retry there without specifying another session.")
                }
                call.currentSession = session
                call.completedIDs = []
                call.incompleteWitnesses = false
                rows = try await readTraceRows(call)
            }
        } catch let error as AutonomyGateError {
            throw error
        } catch let error as ToolFailureError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .object(["status": .string("failed"), "effects": .string("none"), "error": .string(String(describing: error))])
        }
        guard let found = rows else { throw AutonomyGateError.toolDenied(reason: "The trace scope changed while it was read.") }
        return try tracePage(call, rows: found, as: row)
    }

    private func readTraceRows(_ call: TraceSummaryCall) async throws -> TraceRows {
        let reader = TurnTraceRecentReader(dataRootOverride: dataRoot), session = call.effectiveSession, code = call.reach.isCode
        let dispatches = call.nameFilter != nil || call.receiptView
        func rows() -> TraceRows {
            TraceRows(root: dataRoot, turn: call.turn, reach: call.reach, receiptIDs: call.receiptIDs, turnID: call.turnID, kind: call.kindFilter,
                status: call.statusFilter, name: call.nameFilter, since: call.since, effectsOnly: call.effectsOnly, receiptView: call.receiptView,
                fields: call.fields, offset: call.offset, limit: call.limit, session: session,
                completed: call.completedTurns == nil ? nil : call.completedIDs)
        }
        if code, call.receiptIDs == nil, call.turnID == nil {
            if let wanted = call.completedTurns {
                call.completedIDs = try await reader.scan(now: call.now, since: call.since, kinds: Array(TurnTraceEvent.terminalKinds),
                    sessionID: session, into: [String]()) { ids, event in
                        if event.turnId != "unknown", !ids.contains(event.turnId) { ids.append(event.turnId) }
                        return ids.count < wanted
                    }.found
            }
            let scan = try await reader.scan(now: call.now, since: call.since, turns: call.completedTurns == nil ? nil : call.completedIDs,
                kinds: dispatches && call.kindFilter == nil ? ["tool.dispatch"] : nil, kindContains: call.kindFilter, sessionID: session,
                into: rows()) { rows, event in try rows.take(event) }
            (call.scanned, call.unreadable) = (scan.scanned, scan.unreadable)
            var found = scan.found
            try found.finish()
            return found
        }
        let onlyDispatches = call.since != nil && dispatches && call.completedTurns == nil && call.receiptIDs == nil && call.turnID == nil
            && call.kindFilter == nil
        let since = call.since ?? (code || call.receiptIDs != nil ? Date.distantPast : nil)
        let snapshot = try await reader.read(now: call.now, throughNow: true,
            history: call.receiptIDs != nil || call.completedTurns != nil || call.turnID != nil || session != nil,
            since: since, trace: call.turnID, kinds: onlyDispatches ? ["tool.dispatch"] : nil,
            kindContains: call.readKind ? call.kindFilter : nil,
            receipts: call.receiptIDs.map(Set.init),
            sessionID: session, includeFirstRetainedAt: false)
        var events = snapshot.events
        (call.scanned, call.unreadable, call.limitReached) = (events.count, snapshot.unreadable, snapshot.limitReached)
        if let wanted = call.completedTurns {
            let terminals: [TurnTraceEvent]
            if call.receiptIDs != nil {
                let ends = try await reader.read(now: call.now, throughNow: true, history: true, since: since,
                    trace: call.turnID, kinds: Array(TurnTraceEvent.terminalKinds), sessionID: session, includeFirstRetainedAt: false)
                terminals = ends.events
                call.unreadable += ends.unreadable
                call.limitReached = call.limitReached || ends.limitReached
            } else {
                terminals = events.filter { TurnTraceEvent.isTerminalKind($0.kind) }
            }
            for event in terminals.sorted(by: { $0.ts > $1.ts }) where session == nil || event.sessionId == session {
                guard event.turnId != "unknown", !call.completedIDs.contains(event.turnId),
                      call.turnID == nil || event.turnId == call.turnID else { continue }
                call.completedIDs.append(event.turnId)
                if call.completedIDs.count == wanted { break }
            }
        }
        var found = rows()
        if found.showsReceipt, call.receiptIDs != nil || call.turnID != nil {
            let messages = events.compactMap { event in TraceRows.message(event).map { (id: $0.id, at: event.ts) } }
            if let first = messages.map(\.at).min() {
                let witnesses = try await reader.read(
                    now: call.now, throughNow: true, history: true, since: first, kinds: ["tool.dispatch"], messages: Set(messages.map(\.id)),
                    sessionID: session, includeFirstRetainedAt: false)
                guard call.ownSessionOnly || !call.turn.untrustedSteering else {
                    throw AutonomyGateError.toolDenied(reason: "The trace scope changed while reading message facts.")
                }
                found.witness(witnesses.events)
                call.incompleteWitnesses = !witnesses.completeSequences
            }
        }
        events.sort { $0.ts > $1.ts }
        for event in events {
            guard try found.take(event) else { break }
        }
        try found.finish()
        return found
    }

    private func traceFilters(_ call: TraceSummaryCall) throws -> JSONValue? {
        let filters = call.filters, now = Date()
        call.now = try filters.cutoff(now) ?? now
        call.turnID = try filters.text("turn_id")
        call.receiptIDs = filters.receiptIDs
        call.effectsOnly = filters.wire["effects_only"] == .bool(true)
        call.limit = call.reach.rows(filters.limit, usual: 10, most: 50)
        call.offset = max(0, filters.wire["offset"]?.exactIntegerValue ?? 0)
        call.since = try filters.start()
        call.normalizedSessionFilter = try filters.session(turn: call.turn, ownWhenOmitted: !call.receiptView && call.receiptIDs == nil)
        call.completedTurns = (filters.wire["completed_turns"]?.exactIntegerValue).map { call.reach.rows($0, usual: 1, most: 50) }
        call.statusFilter = try filters.text("status")?.lowercased()
        call.nameFilter = try filters.text("name").map { ToolNameAliases.appAction(ToolNameAliases.canonical($0)) ?? $0.lowercased() }
        call.kindFilter = try filters.text("kind")?.lowercased()
        if let kind = call.kindFilter, ToolNameAliases.appAction(kind) != nil || ToolNameAliases.isFoldedAction(kind) {
            let action = ToolNameAliases.appAction(kind) ?? kind
            if let name = call.nameFilter, (ToolNameAliases.appAction(name) ?? name) != action {
                return AppToolExecutor.doorRefusal("trace_kind_is_tool", "kind and name select different actions.",
                    remedy: "correct_arguments", "Choose one action for name and use tool.dispatch for kind.", extra: ["argument_path": .string("args.name")])
            }
            call.kindFilter = nil
            call.nameFilter = action
        }
        let failed = call.receiptView && call.statusFilter.flatMap(ChatToolOutcome.ExactResultClass.init(rawValue:))?.isFailure == true
        call.fields = filters.wire["fields"]?.arrayValue?.compactMap(\.stringValue)
            ?? (call.reach.isCode ? [] : call.receiptIDs?.count == 1 ? ["args", "receipt", "result"] : failed ? ["args"] : [])
        if call.fields.contains(where: { $0.isEmpty }) {
            throw ToolFailureError("fields takes 1–16 payload keys of at most 80 characters.", argumentPath: "fields", effects: .none)
        }
        return nil
    }

    private func readRefs(_ call: TraceSummaryCall, _ rows: [TraceRow]) -> (rows: [TraceRow], note: String?) {
        guard !call.reach.isCode else { return (rows, nil) }
        let known = rows.indices.filter { rows[$0].turnID != "unknown" }
        guard !known.isEmpty else { return (rows, nil) }
        do {
            let refs = try AgentWorkspace.readReferences(
                workspace: ChatWorkspaceBinding.operation(turn: call.turn, invocation: call.invocation, jobs: jobStore),
                known.map { index in
                    var input: [String: JSONValue] = ["turn_id": .string(rows[index].turnID)]
                    input["session_id"] = rows[index].sessionID.map(JSONValue.string)
                    input["receipt_id"] = rows[index].id.map(JSONValue.string)
                    return ("trace_receipts", input, rows[index].id == nil ? "Trace turn" : "Trace call")
                }, dataRoot: dataRoot)
            var told = rows
            for (index, ref) in zip(known, refs) { told[index].readRef = ref.stringValue }
            return (told, "Open one with app {item:read_ref}.")
        } catch {
            return (rows, "Read references were not saved: \(error.localizedDescription)")
        }
    }

    private func tracePage<Row: TraceTold>(_ call: TraceSummaryCall, rows: TraceRows, as row: Row.Type) throws -> JSONValue {
        let offset = call.offset, turnID = call.turnID, receiptIDs = call.receiptIDs, receiptView = call.receiptView, code = call.reach.isCode
        let missingTurn = turnID != nil && !rows.sawTurn
        let completeSequences = !call.limitReached && call.unreadable == 0
        let (kept, refNote) = readRefs(call, rows.rows), told = kept.map { Row($0) }
        var status = missingTurn ? "no_match" : "ok"
        var answer = TracePage<Row>(
            offset: offset, detail: missingTurn ? "No matching turn appeared in this scope and time window." : nil,
            scope: call.effectiveSession != nil ? "session" : "all",
            sessionID: call.effectiveSession, completedTurnIds: call.completedTurns == nil ? nil : call.completedIDs,
            readRefNote: refNote, scanTruncated: call.limitReached, unreadableRows: call.unreadable, scannedCount: call.scanned)
        do {
            let lives = try AppLife.recent(dataRoot).filter { life in rows.shown.map { $0.contains(life.started) || life.ended.map($0.contains) == true } ?? true }
            if !lives.isEmpty { answer.lives = lives.map(\.told) }
        }
        catch { answer.livesNote = "I couldn't read the app's starts and ends. \(error.localizedDescription)" }
        if rows.ticks > 0 { answer.leftOut = "\(rows.ticks) stream.tick. Name that kind to read them." }
        if receiptView {
            if rows.matches > 1 { answer.orderNote = "Non-reads first, newest first." }
            if rows.byItself > 0 {
                answer.leftOut = "\(rows.byItself) automatic dispatches. Include them by name, turn_id or receipt_id."
            }
        }
        if receiptIDs != nil, rows.matches == 0 {
            status = "unavailable"
            answer.detail = rows.unresolved > 0 ? "None of these receipts is in this selection. See each id."
                : rows.withoutOne.values.contains { $0 > 0 }
                ? "The receipt is retained, but another restriction excludes it; emptied_by names which."
                : !completeSequences
                ? "The receipt was not found in incomplete retained evidence. Its absence and the operation's outcome are unknown; do not replay it."
                : "No dispatch receipt matches receipt_id in this scope and time window with these filters. This read cannot establish the outcome. Do not replay it."
        }
        if call.effectsOnly {
            answer.effectsNote = """
                Successful non-read actions, excluding previews and explicit no-effect results. Paired inner/app receipts can describe one action. \
                Dispatch success does not prove the effect still persists.
                """
        }
        if rows.matches == 0 {
            let filters: [(name: String, given: Bool, inRead: Bool)] = [
                ("since", call.since != nil, true), ("before", call.filters.before != nil, true),
                ("completed_turns", call.completedTurns != nil, code && receiptIDs == nil && turnID == nil), ("turn_id", turnID != nil, true),
                ("session_id", call.normalizedSessionFilter != nil, true), ("kind", call.kindFilter != nil, call.readKind),
                ("status", call.statusFilter != nil, false), ("name", call.nameFilter != nil, false), ("effects_only", call.effectsOnly, false),
                ("receipt_id", receiptIDs != nil, true)]
            let emptied = filters.filter { $0.given }.map { filter in
                TraceEmptied(filter: filter.name, matchesWithoutIt: filter.inRead ? nil : rows.withoutOne[filter.name] ?? 0,
                    note: filter.inRead ? "Applied by the read itself, so the rows it left out were not loaded or counted." : nil)
            }
            if !emptied.isEmpty { answer.emptiedBy = emptied }
        }
        func page(_ count: Int) throws -> JSONValue {
            var answer = answer
            let hasMore = rows.matched - offset > count, stopped = hasMore && code && !receiptView
            answer.traces = Array(told.prefix(count))
            answer.count = count
            answer.matchedCount = stopped ? nil : rows.matches
            answer.hasMore = hasMore
            if hasMore {
                var next = call.filters.wire
                if call.ownSessionOnly { next["scope"] = .string("conversation") }
                next["session_id"] = call.effectiveSession.map(JSONValue.string)
                next["offset"] = .int(Int64(offset + count))
                next["before"] = .string(String(call.now.timeIntervalSince1970))
                answer.nextCall = DoorCall(receiptView ? "trace.receipts" : "trace.recent", next)
            }
            var notes: [String] = []
            if stopped { notes.append("Further matches uncounted.") }
            if !completeSequences { notes.append("Incomplete scan.") }
            if rows.unreadableStandings { notes.append("Current exchanges unreadable.") }
            if call.incompleteWitnesses { notes.append("Later message facts may be incomplete.") }
            if rows.unresolved > 0 { notes.append("\(rows.unresolved) unresolved ids. Do not replay them.") }
            let complete = completeSequences && !call.incompleteWitnesses && !rows.unreadableStandings
            if hasMore || !complete || offset > 0 { notes.append("Absence from this page proves nothing.") }
            answer.coverage = TraceCoverage(complete: complete, note: notes.isEmpty ? nil : notes.joined(separator: " "))
            return try answer.answer(status: status)
        }
        if receiptView || code { return try page(told.count) }
        let bounded = try EncodedPrefix.largestPrefix(count: told.count, maximumEncodedBytes: 32 * 1024) { count in
            try page(count).serializedData(pretty: false)
        }
        guard bounded.data.count <= 32 * 1024, bounded.included > 0 || told.isEmpty else {
            return .object(["status": .string("failed"), "effects": .string("none"),
                "detail": .string("Trace filters exceed the response budget. Shorten the filter values and retry.")])
        }
        return try JSONValue.parse(bounded.data)
    }
}

private final class TraceSummaryCall {
    let turn: Turn
    let invocation: ChatToolInvocation
    let filters: TraceFilters
    let receiptView: Bool
    var now = Date.distantPast
    var limit = 0
    var offset = 0
    var effectsOnly = false
    var receiptIDs: [String]?
    var since: Date?
    var completedTurns: Int?
    var kindFilter: String?
    var nameFilter: String?
    var statusFilter: String?
    var normalizedSessionFilter: String?
    var turnID: String?
    var fields: [String] = []
    var readKind: Bool {
        receiptIDs == nil && completedTurns == nil && ((normalizedSessionFilter == nil && turnID == nil)
            || (turnID != nil && kindFilter == TurnTraceEvent.dispatchSettledKind))
    }
    var currentSession: String?
    var ownSessionOnly: Bool { currentSession != nil }
    var effectiveSession: String? { currentSession ?? normalizedSessionFilter }
    var reach: Reach { turn.reach }
    var incompleteWitnesses = false
    var completedIDs: [String] = []
    var scanned = 0
    var unreadable = 0
    var limitReached = false

    init(turn: Turn, invocation: ChatToolInvocation, filters: TraceFilters, receiptView: Bool) {
        self.turn = turn
        self.invocation = invocation
        self.filters = filters
        self.receiptView = receiptView
    }
}
