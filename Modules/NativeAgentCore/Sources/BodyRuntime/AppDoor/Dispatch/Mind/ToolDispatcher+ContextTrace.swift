import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import ProviderRouting
import MacNerves
import Synchronization
// Blueprint: | `ToolDispatcher+ContextTrace.swift` | Shared scope resolution for events, receipts and kept calls, page access checks and validated script selections |


extension ToolDispatcher {
    func impl_context_lookup(args: ContextLookupArgs) async throws -> JSONValue {
        if let type = args.type, type != "lookup_feature_surface" {
            throw AutonomyGateError.toolDenied(reason: "capabilities.lookup type must be lookup_feature_surface.")
        }
        let result = await ContextClient().lookup(query: args.query ?? "")
        guard case .object(var fields) = result.toJSON() else { return result.toJSON() }
        fields["status"] = .string("ok")
        return .object(fields)
    }

    func impl_scratchpad_read(args: ScratchpadReadArgs) async throws -> JSONValue {
        let sessionID = (args.sessionID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionID.isEmpty else {
            throw AutonomyGateError.toolDenied(reason: "scratchpad_read requires session_id")
        }
        guard NativeAgentChatSessionID.isSafePathComponent(sessionID) else {
            throw AutonomyGateError.toolDenied(reason: "scratchpad_read invalid session_id")
        }

        let raw = try await ChatSessionScratch.read(dataRoot: dataRoot, sessionID: sessionID)
        guard case .object(let scratch) = raw else {
            return .object([
                "status": .string("ok"),
                "session_id": .string(sessionID),
                "found": .bool(false),
                "keys": .array([]),
                "entries": .object([:]),
            ])
        }

        if let key = args.key?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            return .object([
                "status": .string("ok"),
                "session_id": .string(sessionID),
                "key": .string(key),
                "found": .bool(scratch[key] != nil),
                "value": scratch[key] ?? .null,
            ])
        }

        let keys = Array(scratch.keys.sorted().prefix(50))
        var entries: [String: JSONValue] = [:]
        for key in keys {
            if let value = scratch[key] {
                entries[key] = value
            }
        }
        return .object([
            "status": .string("ok"),
            "session_id": .string(sessionID),
            "found": .bool(!scratch.isEmpty),
            "keys": .array(keys.map { .string($0) }),
            "entries": .object(entries),
            "truncated": .bool(scratch.count > keys.count),
        ])
    }

    func impl_recent_trace_summary(turn: Turn, invocation: ChatToolInvocation, input: RecentTraceSummaryArgs) async throws -> JSONValue {
        let call = TraceSummaryCall(turn: turn, invocation: invocation, input: input)
        if let answer = try await traceSummaryFilters(call) { return answer }
        let snapshot: TurnTraceRecentReader.Snapshot
        do {
            if !turn.untrustedSteering,
               let requested = try await readTraceSnapshot(call, sessionID: call.normalizedSessionFilter),
               !turn.untrustedSteering {
                snapshot = requested
            } else {
                guard let session = ChatToolSessionInjection.currentSession(turn: turn),
                      call.normalizedSessionFilter == nil || call.normalizedSessionFilter == session,
                      let scoped = try await readTraceSnapshot(call, sessionID: session) else {
                    throw AutonomyGateError.toolDenied(reason: "This trace read requires the calling conversation. Retry there without specifying another session.")
                }
                call.currentSession = session
                snapshot = scoped
            }
        } catch let error as AutonomyGateError {
            throw error
        } catch {
            return .object([
                "status": .string("failed"),
                "error": .string(String(describing: error)),
                "count": .int(0),
                "traces": .array([]),
                "source": .string("detail"),
            ])
        }
        call.witnesses = snapshot.events
        if (call.receiptID != nil || call.turnID != nil), !call.receiptView || call.fields.contains("receipt") {
            let messages = snapshot.events.compactMap { event in Self.messageFacts(event).map { (id: $0.id, at: event.ts) } }
            if let first = messages.map(\.at).min() {
                let witnesses = try await TurnTraceRecentReader(dataRootOverride: dataRoot).read(
                    now: call.now, throughNow: true, history: true, since: first, kinds: ["tool.dispatch"], messages: Set(messages.map(\.id)),
                    sessionID: call.effectiveSession, includeFirstRetainedAt: false)
                guard call.ownSessionOnly || !turn.untrustedSteering else {
                    throw AutonomyGateError.toolDenied(reason: "The trace scope changed while reading message facts.")
                }
                call.witnesses = witnesses.events
                call.incompleteWitnesses = !witnesses.completeSequences
            }
        }
        try traceSummaryRank(call, snapshot: snapshot)
        try traceSummaryPage(call, snapshot: snapshot)
        return try traceSummaryResponse(call, snapshot: snapshot)
    }

    private func readTraceSnapshot(_ call: TraceSummaryCall, sessionID: String?) async throws -> TurnTraceRecentReader.Snapshot? {
        let reader = TurnTraceRecentReader(dataRootOverride: dataRoot)
        let onlyDispatches = call.since != nil && (call.nameFilter != nil || call.receiptView)
            && call.completedTurns == nil && call.receiptID == nil && call.turnID == nil && call.kindFilter == nil
        call.selection = nil
        call.scannedCount = nil
        if onlyDispatches, !call.receiptView, call.statusFilter == nil, let since = call.since,
           let name = call.nameFilter, let pages = call.invocation[DispatchTracePages.self] {
            let key = DispatchTracePages.Key(root: dataRoot, session: sessionID, action: name,
                from: since.timeIntervalSince1970, through: call.now.timeIntervalSince1970)
            if call.offset > 0, let page = pages.current.withLock({ $0 }), page.key == key,
               try await reader.sameDispatchWindow(since: since, through: call.now, sessionID: sessionID,
                   count: page.count, lastSeq: page.lastSeq) {
                call.scannedCount = page.count
                return .init(events: page.matches, lastSeq: page.lastSeq)
            }
            call.selection = key
        }
        let selected = try await reader.read(now: call.now, throughNow: true,
            history: call.receiptID != nil || call.completedTurns != nil || call.turnID != nil || sessionID != nil,
            since: call.since ?? (call.receiptID != nil ? Date.distantPast : nil),
            trace: call.turnID, kinds: onlyDispatches ? ["tool.dispatch"] : nil,
            kindContains: call.readKind ? call.kindFilter : nil,
            receipt: call.receiptID,
            sessionID: sessionID, includeFirstRetainedAt: false)
        guard call.receiptID != nil, call.completedTurns != nil else { return selected }
        if call.turn.untrustedSteering {
            guard let sessionID, sessionID == ChatToolSessionInjection.currentSession(turn: call.turn) else { return nil }
        }
        let terminals = try await reader.read(now: call.now, throughNow: true, history: true, since: call.since,
            trace: call.turnID, kinds: Array(TurnTraceEvent.terminalKinds), sessionID: sessionID, includeFirstRetainedAt: false)
        return .init(events: selected.events + terminals.events, unreadable: selected.unreadable + terminals.unreadable,
                     limitReached: selected.limitReached || terminals.limitReached)
    }

    private func traceSummaryFilters(_ call: TraceSummaryCall) async throws -> JSONValue? {
        let turn = call.turn, input = call.input
        func requireUntaintedGlobalRead(_ view: String) throws {
            guard !turn.untrustedSteering else {
                throw AutonomyGateError.toolDenied(reason: "\(view) reads every conversation; a turn an untrusted agent steers reads only its own.")
            }
        }
        let now = Date()
        if let view = input.view, view != "receipts" {
            var allowed: Set<String> = ["view"]
            if input.scope == "all" { allowed.insert("scope") }
            switch view {
            case "calls": allowed.formUnion(["action", "limit", "before", "since", "scope", "session_id"])
            case "usage":
                allowed.formUnion(["by", "turn_id", "since"])
                if input.by == "turn" { allowed.insert("limit") }
            default: break
            }
            if let key = input.wire.keys.filter({ !allowed.contains($0) }).min() {
                throw ToolFailureError("The \(view) view cannot apply \(key). Nothing was read.", argumentPath: key, effects: .none)
            }
        } else if input.by != nil {
            throw ToolFailureError("by applies only to usage. Nothing was read.", argumentPath: "by", effects: .none)
        }
        var cutoff: Date?
        if let raw = input.before {
            guard let date = Double(raw).map(Date.init(timeIntervalSince1970:)) ?? TurnTraceEvent.parseISO8601(raw),
                  date.timeIntervalSince1970.isFinite else {
                throw ToolFailureError("before takes an ISO-8601 timestamp or epoch seconds. Nothing was read.", argumentPath: "before", effects: .none)
            }
            cutoff = min(date, now)
        }
        func filter(_ key: String, _ raw: String?) throws -> String? {
            guard let raw else { return nil }
            guard let value = raw.trimmedNonEmpty else {
                throw ToolFailureError("\(key) must be nonblank. Nothing was read.", argumentPath: key, effects: .none,
                                       code: "blank_filter", recovery: .correctArguments)
            }
            return value
        }
        let turnID = try filter("turn_id", input.turnID)
        if input.view == "model_calls" {
            try requireUntaintedGlobalRead("model_calls")
            let result = try await TurnTraceRecentReader(dataRootOverride: dataRoot).modelCalls()
            try requireUntaintedGlobalRead("model_calls")
            return result
        }
        let usage = input.view == "usage"
        if usage {
            try requireUntaintedGlobalRead("usage")
        }
        let requestedLimit = input.limit?.wire.exactIntegerValue ?? 10
        let limit = max(1, min(requestedLimit, 50))
        let offset = max(0, input.offset?.wire.exactIntegerValue ?? 0)
        let effectsOnly = input.effectsOnly == true
        let receiptID = try filter("receipt_id", input.receiptID)
        let receiptView = effectsOnly || input.view == "receipts"
        let since: Date?
        if let raw = input.since {
            since = NativeTimestampFormat.parseISO8601(raw) ?? {
                let day = ISO8601DateFormatter()
                day.formatOptions = [.withFullDate]
                day.timeZone = .current
                return day.date(from: raw)
            }()
            guard since != nil else {
                throw AutonomyGateError.toolDenied(reason: "since must be a local date word, a date (2026-12-02) or an ISO-8601 timestamp with Z or an offset.")
            }
        } else { since = usage ? Calendar.current.startOfDay(for: now) : nil }
        if usage, let since {
            let by = input.by ?? "model"
            guard ["model", "surface", "day", "turn"].contains(by), since <= now else {
                throw AutonomyGateError.toolDenied(reason: "Usage requires by model, surface, day or turn and since no later than now.")
            }
            let result = try await TurnTraceRecentReader(dataRootOverride: dataRoot).usage(since: since, now: now, by: by,
                turn: turnID, limit: by == "turn" ? limit : nil)
            try requireUntaintedGlobalRead("usage")
            return result
        }
        let sessionFilter = try filter("session_id", input.sessionID)
        switch input.scope {
        case nil, "conversation"?:
            if let sessionFilter {
                call.normalizedSessionFilter = sessionFilter
            } else if input.scope == "conversation" || (input.view != "calls" && !receiptView && receiptID == nil) {
                guard let verified = turn.verifiedSessionID.trimmedNonEmpty else {
                    throw ToolFailureError("Select a session_id or scope:all. No calling conversation was verified.",
                                           argumentPath: "scope", effects: .none)
                }
                call.normalizedSessionFilter = verified
            }
        case "all"? where sessionFilter == nil: break
        case "all"?:
            throw ToolFailureError("scope:all reads every conversation; session_id names one. Give one of them. Nothing was read.",
                                   argumentPath: "session_id", effects: .none)
        default: throw ToolFailureError("scope is conversation or all. Nothing was read.", argumentPath: "scope", effects: .none)
        }
        if input.view == "calls" {
            return try await traceCalls(turn: turn, input: input, since: since, through: cutoff, sessionID: call.normalizedSessionFilter)
        }
        let completedTurns = (input.completedTurns?.wire.exactIntegerValue).map { max(1, min($0, 50)) }
        let kindFilter = try filter("kind", input.kind)?.lowercased()
        let statusFilter = try filter("status", input.status)?.lowercased()
        func selector(_ raw: String?) -> String? {
            raw.map { ToolNameAliases.appAction(ToolNameAliases.canonical($0)) ?? $0.lowercased() }
        }
        let named = selector(try filter("name", input.name)), acted = selector(try filter("action", input.action))
        if let named, let acted, named != acted {
            return AppToolExecutor.doorRefusal("trace_action_conflict", "name and action select different actions.",
                remedy: "correct_arguments", "Give one action, as name or as action.", extra: ["argument_path": .string("args.action")])
        }
        let nameFilter = named ?? acted
        if let kindFilter, ToolNameAliases.appAction(kindFilter) != nil || ToolNameAliases.isFoldedAction(kindFilter) {
            let action = ToolNameAliases.appAction(kindFilter) ?? kindFilter
            if let nameFilter, (ToolNameAliases.appAction(nameFilter) ?? nameFilter) != action {
                return AppToolExecutor.doorRefusal("trace_kind_is_tool", "kind and name select different actions.",
                    remedy: "correct_arguments", "Choose one action for name and use tool.dispatch for kind.", extra: ["argument_path": .string("args.name")])
            }
            var next = input.wire
            next["session_id"] = call.normalizedSessionFilter.map(JSONValue.string)
            next["kind"] = .string("tool.dispatch")
            next["name"] = .string(action)
            return AppToolExecutor.doorRefusal("trace_kind_is_tool", "kind selects an event type. name selects an action.",
                remedy: "correct_route", "Read the dispatch events for this action.", next: ["action": .string("trace.recent"), "args": .object(next)])
        }
        let fields = input.fields ?? []
        if fields.contains(where: { $0.isEmpty }) {
            throw ToolFailureError("fields takes 1–16 payload keys of at most 80 characters.", argumentPath: "fields", effects: .none)
        }
        call.now = cutoff ?? now; call.limit = limit; call.offset = offset; call.effectsOnly = effectsOnly; call.receiptID = receiptID
        call.receiptView = receiptView; call.since = since; call.completedTurns = completedTurns; call.kindFilter = kindFilter
        call.nameFilter = nameFilter; call.statusFilter = statusFilter
        call.turnID = turnID; call.fields = fields
        return nil
    }

    private func traceSummaryRank(_ call: TraceSummaryCall, snapshot: TurnTraceRecentReader.Snapshot) throws {
        let turn = call.turn, completedTurns = call.completedTurns, turnID = call.turnID, receiptView = call.receiptView
        var events = snapshot.events
        if let session = call.effectiveSession {
            events.removeAll { $0.sessionId != session }
        }
        events.sort { $0.ts > $1.ts }
        var completedIDs: [String] = []
        if let completedTurns {
            for event in events where TurnTraceEvent.isTerminalKind(event.kind) {
                guard event.turnId != "unknown", !completedIDs.contains(event.turnId),
                      turnID == nil || event.turnId == turnID else { continue }
                completedIDs.append(event.turnId)
                if completedIDs.count == completedTurns { break }
            }
        }

        func nonReadReceipt(_ event: TurnTraceEvent) throws -> Bool {
            guard event.kind == "tool.dispatch", case .object(let payload) = event.payload,
                  payload["phase"] == .string("end") else { return false }
            let receipt = if case .object(let receipt)? = payload["receipt"] { receipt } else { [String: JSONValue]() }
            let result = if case .object(let result)? = receipt["resultReceipt"] { result } else { [String: JSONValue]() }
            let action = receipt["action"]?.stringValue ?? payload["name"]?.stringValue ?? payload["tool"]?.stringValue ?? ""
            let arguments = payload["args"]?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) }
            let args = if case .object(let args)? = arguments { args } else { [String: JSONValue]() }
            let policy = try AppActionBinding.action(input: ["action": .string(action), "args": args["args"] ?? .object(args)], turn: turn)
            return result["effects"] == .string("occurred")
                || (policy?.read == false && (arguments != nil || policy?.readWhen.isEmpty == true))
        }
        if call.receiptID != nil, completedTurns != nil {
            events.removeAll { $0.kind != "tool.dispatch" }
        }
        if receiptView {
            var ranked: [TurnTraceEvent] = [], reads: [TurnTraceEvent] = []
            ranked.reserveCapacity(events.count)
            for event in events {
                if try nonReadReceipt(event) { ranked.append(event) }
                else { reads.append(event) }
            }
            call.nonReadCount = ranked.count
            ranked.append(contentsOf: reads)
            events = ranked
        }
        call.completedIDs = completedIDs; call.ranked = events
    }

    private func traceSummaryPage(_ call: TraceSummaryCall, snapshot: TurnTraceRecentReader.Snapshot) throws {
        let ranked = call.ranked, since = call.since, completedTurns = call.completedTurns, completedIDs = call.completedIDs
        let turnID = call.turnID
        let receiptID = call.receiptID, kindFilter = call.kindFilter, statusFilter = call.statusFilter, nameFilter = call.nameFilter
        let receiptView = call.receiptView, effectsOnly = call.effectsOnly, offset = call.offset, fields = call.fields, limit = call.limit
        let payloadLimit = 8 * 1024
        var summaries: [JSONValue] = []
        var selected: [TurnTraceEvent] = []
        var matched = 0, payloadBytes = 0, summaryBytes = 0
        var pageFull = false
        var withoutOne: [String: Int] = [:]
        lazy var witnesses = Dictionary(grouping: call.witnesses.compactMap { event in Self.messageFacts(event).map { (event: event, read: $0) } },
                                        by: { $0.read.id }).mapValues { $0.sorted { $0.event.ts > $1.event.ts } }
        func payloadTitle(_ payload: [String: JSONValue]) -> String {
            payload["name"]?.stringValue ?? payload["tool"]?.stringValue ?? payload["model"]?.stringValue ?? ""
        }
        func matchesName(_ name: String, in payload: [String: JSONValue]) -> Bool {
            if payload["receipt"]?.objectValue?["action"]?.stringValue?.lowercased() == name { return true }
            let title = payloadTitle(payload)
            return name == (ToolNameAliases.appAction(ToolNameAliases.canonical(title)) ?? title.lowercased())
        }
        for (index, event) in ranked.enumerated() {
            let kind = event.kind
            var payload = event.payload.objectValue ?? [:]
            if let receiptID {
                guard payload["phase"] == .string("end"), case .object(let receipt)? = payload["receipt"],
                      receipt["id"] == .string(receiptID) else { continue }
            }
            if receiptView, kind != "tool.dispatch" || payload["phase"] != .string("end") { continue }
            let effected = if effectsOnly, index < call.nonReadCount, let receipt = payload["receipt"]?.objectValue,
                receipt["preview"] != .bool(true),
                receipt["resultClass"] == .string("succeeded"), case .object(let result)? = receipt["resultReceipt"],
                result["effects"] != .string("none"), result["execution"] != .string("not_run") { true } else { false }
            var excluded: [String] = []
            if let since, event.ts < since { excluded.append("since") }
            if let turnID, !turnID.isEmpty, event.turnId != turnID { excluded.append("turn_id") }
            if let kindFilter, !kind.lowercased().contains(kindFilter) { excluded.append("kind") }
            if let statusFilter, (payload["status"]?.stringValue ?? "").lowercased() != statusFilter { excluded.append("status") }
            if let nameFilter, kind != "tool.dispatch" || !matchesName(nameFilter, in: payload) { excluded.append("name") }
            if effectsOnly, !effected { excluded.append("effects_only") }
            if completedTurns != nil, !completedIDs.contains(event.turnId) {
                if excluded.isEmpty { withoutOne["completed_turns", default: 0] += 1 }
                continue
            }
            if excluded.count == 1 { withoutOne[excluded[0], default: 0] += 1 }
            guard excluded.isEmpty else { continue }
            matched += 1
            if call.selection != nil, matched <= DispatchTracePages.maximumMatches { selected.append(event) }
            guard matched > offset, summaries.count < limit, !pageFull else { continue }
            let title = payloadTitle(payload)
            let status = payload["status"]?.stringValue ?? ""
            let receipt = payload["receipt"]?.objectValue
            let action = receipt?["action"]?.stringValue
            payload = TurnTracePersistLane.withoutCalled(payload)
            if let send = Self.messageFacts(event) {
                var later: [JSONValue] = []
                for key in ["accepted", "reached", "read"] {
                    guard let witness = witnesses[send.id]?.first(where: { witness in
                              let state = witness.read.facts[key]?.objectValue?["state"]
                              return witness.event.ts > event.ts && state != nil && state != .string("unknown")
                          }),
                          witness.read.facts[key] != send.facts[key], case .object(var fact)? = witness.read.facts[key] else { continue }
                    fact["fact"] = .string(key)
                    fact["at"] = .string(witness.event.ts.ISO8601Format())
                    fact["receipt_id"] = witness.read.receipt["id"]
                    later.append(.object(fact))
                }
                if !later.isEmpty {
                    var receipt = send.receipt
                    receipt["later_facts"] = TurnTraceRedactor.redactValue(.array(later))
                    payload["receipt"] = .object(receipt)
                }
            }
            var summary: [String: JSONValue] = [
                "id": receipt?["id"] ?? .null,
                "turn_id": .string(event.turnId),
                "session_id": event.sessionId.map(JSONValue.string) ?? .null,
            ]
            if receiptView {
                let result = receipt?["resultReceipt"]?.objectValue
                let reason = payload["errorDetail"]?.stringValue ?? receipt?["errorDetail"]?.stringValue ?? receipt?["outcomeDetail"]?.stringValue
                    ?? result?["reason"]?.stringValue ?? result?["detail"]?.stringValue ?? result?["message"]?.stringValue
                    ?? receipt?["reason"]?.stringValue.flatMap { $0 == "tool dispatch completed" ? nil : $0 }
                let outcome = status == "waiting" ? status : receipt?["resultClass"]?.stringValue ?? status
                let name = (action ?? title).split(whereSeparator: \.isNewline).joined(separator: " ")
                var line = "\(NativeTimestampFormat.localInstant(event.ts.ISO8601Format(), in: .current)) \(String(name.unicodeScalars.prefix(80))) \(outcome)"
                if let reason, let detail = ChatToolOutcome.failureDetail(.string(reason)) {
                    line += " — " + detail
                }
                let scalars = line.unicodeScalars
                let bounded = try EncodedPrefix.largestPrefix(count: scalars.count, maximumEncodedBytes: 480) { count in
                    try JSONValue.string(String(scalars.prefix(count))).serializedData(pretty: false)
                }
                summary["line"] = .string(String(scalars.prefix(bounded.included)))
            } else {
                summary["kind"] = .string(kind)
                summary["title"] = .string(String(title.prefix(160)))
                summary["status"] = .string(status)
                summary["createdAt"] = event.jsonRow.objectValue?["ts"] ?? .null
                summary["surface"] = event.surface.map(JSONValue.string) ?? .null
                summary["payload_keys"] = .array(payload.keys.sorted().prefix(30).map(JSONValue.string))
                summary["receipt"] = payload["receipt"] ?? .null
            }
            if !fields.isEmpty {
                var selected: [String: JSONValue] = [:]
                var selectedBytes = "{}".utf8.count
                var truncated = false
                for key in fields {
                    guard let value = payload[key] else { continue }
                    if key == "result", kind == "tool.dispatch", ["trace.recent", "recent_trace_summary"].contains(action ?? title) {
                        truncated = true
                        continue
                    }
                    var candidate = selected
                    candidate[key] = value
                    let redacted = TurnTraceRedactor.redactValue(.object(candidate))
                    let bytes = try redacted.serializedData(pretty: false).count
                    if bytes <= payloadLimit, case .object(let safe) = redacted {
                        selected = safe
                        selectedBytes = bytes
                    } else {
                        truncated = true
                    }
                }
                guard payloadBytes + selectedBytes <= payloadLimit else {
                    pageFull = true
                    continue
                }
                payloadBytes += selectedBytes
                summary["payload"] = .object(selected)
                summary["payload_truncated"] = .bool(truncated)
            }
            if !receiptView {
                let byteCount = try JSONValue.object(summary).serializedData(pretty: false).count
                if summaryBytes + byteCount > 24 * 1024 {
                    pageFull = true
                    continue
                }
                summaryBytes += byteCount
            }
            summaries.append(.object(summary))
        }
        guard !pageFull || !summaries.isEmpty else {
            throw ToolFailureError("One trace event exceeds the page budget. Narrow the requested fields or event filters.", effects: .none)
        }
        call.summaries = summaries; call.matched = matched; call.withoutOne = withoutOne
        if let key = call.selection, let pages = call.invocation[DispatchTracePages.self],
           matched == selected.count, matched > offset + summaries.count, snapshot.completeSequences,
           let lastSeq = snapshot.lastSeq, !selected.contains(where: { Self.messageFacts($0) != nil }) {
            let page = DispatchTracePages.Selection(key: key, count: snapshot.events.count, lastSeq: lastSeq, matches: selected)
            pages.current.withLock { $0 = page }
        }
    }

    private static func messageFacts(_ event: TurnTraceEvent) -> (receipt: [String: JSONValue], facts: [String: JSONValue], id: String)? {
        guard event.kind == "tool.dispatch", case .object(let payload) = event.payload, payload["phase"] == .string("end"),
              case .object(let receipt)? = payload["receipt"],
              case .object(let facts)? = receipt["resultReceipt"]?.objectValue?["message_facts"],
              case .string(let id)? = facts["id"] else { return nil }
        return (receipt, facts, id)
    }

    private func traceSummaryResponse(_ call: TraceSummaryCall, snapshot: TurnTraceRecentReader.Snapshot) throws -> JSONValue {
        let input = call.input, turn = call.turn, invocation = call.invocation, offset = call.offset
        let normalizedSessionFilter = call.normalizedSessionFilter, turnID = call.turnID
        let completedIDs = call.completedIDs, completedTurns = call.completedTurns, receiptView = call.receiptView
        let receiptID = call.receiptID, effectsOnly = call.effectsOnly
        var summaries = call.summaries
        let missingTurn = turnID != nil && !call.ranked.contains { $0.turnId == turnID }
        let reads = summaries.compactMap { value -> (tool: String, input: [String: JSONValue], title: String)? in
            guard case .object(let row) = value, let id = row["turn_id"]?.stringValue else { return nil }
            return ("recent_trace_summary", ["turn_id": .string(id), "view": .string("receipts"), "session_id": row["session_id"] ?? .null], "Trace turn")
        }
        let refs: [JSONValue]
        let refNote: String
        do {
            refs = try AgentWorkspace.readReferences(workspace: ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: jobStore),
                reads, dataRoot: dataRoot)
            refNote = "Open an observed read_ref with app {item:ref}. Its exact turn and session are bound server-side."
        } catch {
            refs = reads.map { _ in .null }
            refNote = "Read references were not saved: \(error.localizedDescription)"
        }
        summaries = summaries.enumerated().map { index, value in
            guard case .object(var row) = value else { return value }
            if refs[index] != .null { row["read_ref"] = row["turn_id"] == .string("unknown") ? .null : refs[index] }
            return .object(row)
        }
        let lives: JSONValue, livesNote: String
        do {
            lives = .array(try BodyReport.lives(dataRoot))
            livesNote = "The app's lives, newest first, with how each ended. A row older than lives[0].started_at happened before the latest start."
        } catch {
            lives = .null
            livesNote = "The record of the app's starts and ends could not be read: \(error.localizedDescription)"
        }
        var response: [String: JSONValue] = [
            "status": .string(missingTurn ? "no_match" : "ok"),
            "lives": lives,
            "lives_note": .string(livesNote),
            "detail": missingTurn ? .string("No matching turn appeared in this scope and time window.") : .null,
            "candidate_turn_ids": .array([]),
            "candidate_turn_refs": .array([]),
            "read_ref_note": .string(refNote),
            "source": .string("detail"),
            "sources": .array([.string("detail")]),
            "scan_truncated": .bool(snapshot.limitReached),
            "unreadable_rows": .int(Int64(snapshot.unreadable)),
            "completed_turn_ids": .array(completedIDs.map(JSONValue.string)),
            "requested_completed_turns": completedTurns.map { .int(Int64($0)) } ?? .null,
            "shown_note": .string("shown is an action label, not evidence that the screen moved."),
            "scanned_count": .int(Int64(call.scannedCount ?? snapshot.events.count)),
            "session_id": call.effectiveSession.map(JSONValue.string) ?? .null,
            "scope": .string(call.effectiveSession != nil
                ? "session" : "all: every conversation and the background life (rows with session_id null)"),
        ]
        if receiptView {
            response["order_note"] = .string("""
                Non-read actions first, then reads; newest first within each group. For recorded effects, read the id as receipt_id with fields:["receipt"].
                """)
        }
        if receiptID != nil, call.matched == 0 {
            response["status"] = .string("unavailable")
            response["detail"] = .string(call.withoutOne.values.contains { $0 > 0 }
                ? "The receipt is retained, but another restriction excludes it; emptied_by names which."
                : !snapshot.completeSequences
                ? "The receipt was not found in incomplete retained evidence. Its absence and the operation's outcome are unknown; do not replay it."
                : "No dispatch receipt matches receipt_id in this scope and time window with these filters. This read cannot establish the outcome. Do not replay it.")
        }
        if effectsOnly {
            response["effects_note"] = .string("""
                Successful non-read actions, excluding previews and explicit no-effect results. Paired inner/app receipts can describe one action. \
                Dispatch success does not prove the effect still persists.
                """)
        }
        if call.matched == 0 {
            let filters: [(name: String, given: Bool, inRead: Bool)] = [
                ("since", call.since != nil, true), ("before", input.before != nil, true),
                ("completed_turns", completedTurns != nil, false), ("turn_id", turnID != nil, true),
                ("session_id", normalizedSessionFilter != nil, true), ("kind", call.kindFilter != nil, call.readKind),
                ("status", call.statusFilter != nil, false), ("name", call.nameFilter != nil, false), ("effects_only", effectsOnly, false),
                ("receipt_id", receiptID != nil, true)]
            let rows: [JSONValue] = filters.filter { $0.given }.map { filter in
                filter.inRead
                    ? .object(["filter": .string(filter.name), "matches_without_it": .null,
                               "note": .string("Applied by the read itself, so the rows it left out were not loaded or counted.")])
                    : .object(["filter": .string(filter.name), "matches_without_it": .int(Int64(call.withoutOne[filter.name] ?? 0))])
            }
            if !rows.isEmpty { response["emptied_by"] = .array(rows) }
        }
        func page(_ count: Int) -> JSONValue {
            var response = response
            let hasMore = call.matched - offset > count
            response["count"] = .int(Int64(count))
            response["offset"] = .int(Int64(offset))
            response["matched_count"] = .int(Int64(call.matched))
            response["traces"] = .array(Array(summaries.prefix(count)))
            response["has_more"] = .bool(hasMore)
            response["next_call"] = .null
            if hasMore {
                var next = input.wire
                if call.ownSessionOnly { next["scope"] = .string("conversation") }
                next["session_id"] = call.effectiveSession.map(JSONValue.string)
                next["offset"] = .int(Int64(offset + count))
                next["before"] = .string(String(call.now.timeIntervalSince1970))
                response["next_call"] = .object(["tool": .string("app"), "input": .object(["action": .string("trace.recent"), "args": .object(next)])])
            }
            var coverage = "Showing \(count) of \(call.matched) matches in the scanned window."
            if !snapshot.completeSequences { coverage += " The scan was incomplete." }
            if call.incompleteWitnesses { coverage += " Later message facts may be incomplete." }
            if hasMore { coverage += " More matches remain. Follow next_call." }
            if response["emptied_by"] != nil {
                coverage += " emptied_by counts, for each restriction, the rows in this window that every other restriction lets through."
            }
            if call.matched == 0, let since = call.since {
                coverage += " Nothing matched since \(NativeTimestampFormat.localInstant(since.ISO8601Format(), in: .current)) in this window."
            }
            let complete = snapshot.completeSequences && !call.incompleteWitnesses
            if hasMore || !complete || offset > 0 {
                coverage += " Absence from this page proves nothing."
            }
            response["coverage"] = .object(["complete": .bool(complete), "note": .string(coverage)])
            return .object(response)
        }
        if receiptView { return page(summaries.count) }
        let bounded = try EncodedPrefix.largestPrefix(count: summaries.count, maximumEncodedBytes: 32 * 1024) { count in
            try page(count).serializedData(pretty: false)
        }
        guard bounded.data.count <= 32 * 1024, bounded.included > 0 || summaries.isEmpty else {
            return .object(["status": .string("failed"), "effects": .string("none"),
                "detail": .string("Trace filters exceed the response budget. Shorten the filter values and retry.")])
        }
        return try JSONValue.parse(bounded.data)
    }

}

final class DispatchTracePages: ToolInvocationPart, Sendable {
    static let unset: DispatchTracePages? = nil
    static let maximumMatches = 256
    struct Key: Sendable, Equatable {
        let root: URL
        let session: String?
        let action: String
        let from: TimeInterval
        let through: TimeInterval
    }
    struct Selection: Sendable {
        let key: Key
        let count: Int
        let lastSeq: Int64
        let matches: [TurnTraceEvent]
    }
    let current = Mutex<Selection?>(nil)
}

private final class TraceSummaryCall {
    var selection: DispatchTracePages.Key?
    var scannedCount: Int?
    let turn: Turn
    let invocation: ChatToolInvocation
    let input: RecentTraceSummaryArgs
    var now = Date.distantPast
    var limit = 0
    var offset = 0
    var effectsOnly = false
    var receiptID: String?
    var receiptView = false
    var since: Date?
    var completedTurns: Int?
    var kindFilter: String?
    var nameFilter: String?
    var statusFilter: String?
    var normalizedSessionFilter: String?
    var turnID: String?
    var fields: [String] = []
    var readKind: Bool {
        receiptID == nil && completedTurns == nil && ((normalizedSessionFilter == nil && turnID == nil)
            || (turnID != nil && kindFilter == TurnTraceEvent.dispatchSettledKind))
    }
    var currentSession: String?
    var ownSessionOnly: Bool { currentSession != nil }
    var effectiveSession: String? { currentSession ?? normalizedSessionFilter }
    var witnesses: [TurnTraceEvent] = []
    var incompleteWitnesses = false
    var completedIDs: [String] = []
    var ranked: [TurnTraceEvent] = []
    var nonReadCount = 0
    var summaries: [JSONValue] = []
    var matched = 0
    var withoutOne: [String: Int] = [:]

    init(turn: Turn, invocation: ChatToolInvocation, input: RecentTraceSummaryArgs) {
        self.turn = turn
        self.invocation = invocation
        self.input = input
    }
}
