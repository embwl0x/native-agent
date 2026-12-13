import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import ProviderRouting
import MacNerves
// Blueprint: | `ToolDispatcher+ContextTrace.swift` | Context and trace; refuse events without a verified session, exact session ID or scope:all. |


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
        let currentSession = ChatToolSessionInjection.currentSession(turn: turn)
        var ownSessionOnly = turn.untrustedSteering
        let snapshot: TurnTraceRecentReader.Snapshot
        do {
            if ownSessionOnly {
                snapshot = try await readScopedTraceSnapshot(call, currentSession: currentSession)
            } else {
                let globalSnapshot = try await readTraceSnapshot(call, sessionID: call.normalizedSessionFilter)
                if turn.untrustedSteering {
                    ownSessionOnly = true
                    snapshot = try await readScopedTraceSnapshot(call, currentSession: currentSession)
                } else {
                    snapshot = globalSnapshot
                }
            }
        } catch {
            return .object([
                "status": .string("failed"),
                "error": .string(String(describing: error)),
                "count": .int(0),
                "traces": .array([]),
                "source": .string("detail"),
            ])
        }
        call.ownSessionOnly = ownSessionOnly
        call.currentSession = ownSessionOnly ? currentSession : nil
        call.witnesses = snapshot.events
        if call.receiptID != nil, let message = snapshot.events.lazy.compactMap({ Self.messageFacts($0)?.id }).first,
           !ownSessionOnly || currentSession != nil {
            call.witnesses = try await TurnTraceRecentReader(dataRootOverride: dataRoot).read(
                now: call.anchorDate ?? call.now, history: true, since: Date.distantPast, kinds: ["tool.dispatch"], message: message,
                sessionID: ownSessionOnly ? currentSession : nil, includeFirstRetainedAt: false).events
        }
        try traceSummaryRank(call, snapshot: snapshot)
        try traceSummaryPage(call)
        return try traceSummaryResponse(call, snapshot: snapshot)
    }

    private func readScopedTraceSnapshot(_ call: TraceSummaryCall, currentSession: String?) async throws -> TurnTraceRecentReader.Snapshot {
        guard let currentSession else { return TurnTraceRecentReader.Snapshot(events: []) }
        if let filter = call.normalizedSessionFilter, filter != currentSession {
            return TurnTraceRecentReader.Snapshot(events: [])
        }
        return try await readTraceSnapshot(call, sessionID: currentSession)
    }

    private func readTraceSnapshot(_ call: TraceSummaryCall, sessionID: String?) async throws -> TurnTraceRecentReader.Snapshot {
        let settledTurn = call.kindFilter == TurnTraceEvent.dispatchSettledKind && call.turnID?.isEmpty == false ? call.turnID : nil
        return try await TurnTraceRecentReader(dataRootOverride: dataRoot).read(now: call.anchorDate ?? call.now,
            history: call.receiptID != nil || call.completedTurns != nil || call.turnID?.isEmpty == false || sessionID != nil,
            since: call.since ?? (call.receiptID != nil ? Date.distantPast : nil),
            holding: call.receiptID != nil ? ["tool.dispatch"] : [],
            trace: settledTurn,
            kinds: call.receiptID != nil ? ["tool.dispatch"] : nil,
            kindContains: call.receiptID == nil && call.completedTurns == nil && call.normalizedSessionFilter == nil
                && call.turnID?.isEmpty != false
                ? call.kindFilter : nil,
            receipt: call.receiptID,
            sessionID: sessionID, includeFirstRetainedAt: false)
    }

    private func traceSummaryFilters(_ call: TraceSummaryCall) async throws -> JSONValue? {
        let turn = call.turn, input = call.input
        func requireUntaintedGlobalRead(_ view: String) throws {
            guard !turn.untrustedSteering else {
                throw AutonomyGateError.toolDenied(reason: "\(view) reads every conversation; a turn an untrusted agent steers reads only its own.")
            }
        }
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
        let now = Date()
        let requestedLimit = input.limit?.wire.exactIntegerValue ?? 10
        let limit = max(1, min(requestedLimit, 50))
        let offset = max(0, input.offset?.wire.exactIntegerValue ?? 0)
        let effectsOnly = input.effectsOnly == true
        let receiptID = input.receiptID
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
            let usageTurn = input.turnID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = try await TurnTraceRecentReader(dataRootOverride: dataRoot).usage(since: since, now: now, by: by,
                turn: usageTurn?.isEmpty == false ? usageTurn : nil, limit: by == "turn" ? limit : nil)
            try requireUntaintedGlobalRead("usage")
            return result
        }
        let sessionFilter = input.sessionID.trimmedNonEmpty
        switch input.scope {
        case nil, "conversation"?:
            if let sessionFilter {
                call.normalizedSessionFilter = sessionFilter
            } else if !receiptView, receiptID == nil {
                call.normalizedSessionFilter = turn.verifiedSessionID.trimmedNonEmpty
            }
        case "all"? where sessionFilter == nil: break
        case "all"?:
            throw ToolFailureError("scope:all reads every conversation; session_id names one. Give one of them. Nothing was read.",
                                   argumentPath: "session_id", effects: .none)
        default: throw ToolFailureError("scope is conversation or all. Nothing was read.", argumentPath: "scope", effects: .none)
        }
        let completedTurns = (input.completedTurns?.wire.exactIntegerValue).map { max(1, min($0, 50)) }
        let kindFilter = input.kind
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }
        let nameFilter = input.name.map { ToolNameAliases.appAction(ToolNameAliases.canonical($0)) ?? $0.trimmingCharacters(
            in: .whitespacesAndNewlines).lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }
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
        let statusFilter = input.status
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }
        let turnID = input.turnID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = input.fields ?? []
        if fields.contains(where: { $0.isEmpty }) {
            throw ToolFailureError("fields takes 1–16 payload keys of at most 80 characters.", argumentPath: "fields", effects: .none)
        }
        var anchorDate: Date?
        if let raw = input.before {
            guard let date = Double(raw).map(Date.init(timeIntervalSince1970:)) ?? TurnTraceEvent.parseISO8601(raw) else {
                throw ToolFailureError("before takes the timestamp a next_call carries. Nothing was read.", argumentPath: "before", effects: .none)
            }
            anchorDate = min(date, now)
        }
        call.now = now; call.limit = limit; call.offset = offset; call.effectsOnly = effectsOnly; call.receiptID = receiptID
        call.receiptView = receiptView; call.since = since; call.completedTurns = completedTurns; call.kindFilter = kindFilter
        call.nameFilter = nameFilter; call.statusFilter = statusFilter
        call.turnID = turnID; call.fields = fields; call.anchorDate = anchorDate
        return nil
    }

    private func traceSummaryRank(_ call: TraceSummaryCall, snapshot: TurnTraceRecentReader.Snapshot) throws {
        let turn = call.turn, normalizedSessionFilter = call.normalizedSessionFilter, anchorDate = call.anchorDate
        let completedTurns = call.completedTurns, turnID = call.turnID, receiptView = call.receiptView
        let sessionTurnIDs: Set<String>
        if let normalizedSessionFilter {
            sessionTurnIDs = Set(snapshot.events.compactMap { event in
                event.sessionId == normalizedSessionFilter && event.turnId != "unknown"
                    ? event.turnId
                    : nil
            })
        } else {
            sessionTurnIDs = []
        }

        var events = snapshot.events.filter { event in
            !call.ownSessionOnly || call.currentSession.map { event.sessionId == $0 } == true
        }.sorted(by: { $0.ts > $1.ts })
        if let anchorDate { events = events.filter { $0.ts <= anchorDate } }
        func completed(bySession: Bool, byTurn: Bool) -> [String] {
            guard let completedTurns else { return [] }
            var ids: [String] = []
            for event in events where TurnTraceEvent.isTerminalKind(event.kind) {
                guard event.turnId != "unknown", !ids.contains(event.turnId),
                      !bySession || normalizedSessionFilter == nil || sessionTurnIDs.contains(event.turnId),
                      !byTurn || turnID?.isEmpty != false || event.turnId == turnID else { continue }
                ids.append(event.turnId)
                if ids.count == completedTurns { break }
            }
            return ids
        }
        let completedIDs = completed(bySession: true, byTurn: true)
        call.completedWithoutSession = completed(bySession: false, byTurn: true)
        call.completedWithoutTurn = completed(bySession: true, byTurn: false)

        let anchor: JSONValue = events.first.map { JSONValue.string(String($0.ts.timeIntervalSince1970)) } ?? .null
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
        let classified = try events.map { (event: $0, nonRead: try receiptView && nonReadReceipt($0)) }
        let ranked = receiptView ? classified.filter(\.nonRead) + classified.filter { !$0.nonRead } : classified
        events = ranked.map(\.event)
        call.sessionTurnIDs = sessionTurnIDs; call.events = events; call.completedIDs = completedIDs; call.anchor = anchor; call.ranked = ranked
    }

    private func traceSummaryPage(_ call: TraceSummaryCall) throws {
        let ranked = call.ranked, since = call.since, completedTurns = call.completedTurns, completedIDs = call.completedIDs
        let turnID = call.turnID, normalizedSessionFilter = call.normalizedSessionFilter, sessionTurnIDs = call.sessionTurnIDs
        let receiptID = call.receiptID, kindFilter = call.kindFilter, statusFilter = call.statusFilter, nameFilter = call.nameFilter
        let receiptView = call.receiptView, effectsOnly = call.effectsOnly, offset = call.offset, fields = call.fields, limit = call.limit
        var remainingPayloadBytes = 8 * 1024
        var summaries: [JSONValue] = []
        var matched = 0, summaryBytes = 0
        var pageFull = false
        var withoutOne: [String: Int] = [:]
        let witnesses = Dictionary(grouping: call.witnesses.compactMap { event in Self.messageFacts(event).map { (event: event, read: $0) } },
                                   by: { $0.read.id }).mapValues { $0.sorted { $0.event.ts > $1.event.ts } }
        for (event, nonRead) in ranked {
            let kind = event.kind
            var payload: [String: JSONValue]
            if case .object(let object) = event.payload {
                payload = object
            } else {
                payload = [:]
            }
            let status = payload["status"]?.stringValue ?? ""
            if let receiptID {
                guard payload["phase"] == .string("end"), case .object(let receipt)? = payload["receipt"],
                      receipt["id"] == .string(receiptID) else { continue }
            }
            if receiptView, kind != "tool.dispatch" || payload["phase"] != .string("end") { continue }
            let title = payload["name"]?.stringValue
                ?? payload["tool"]?.stringValue
                ?? payload["model"]?.stringValue
                ?? ""
            let receipt = payload["receipt"]?.objectValue
            let action = receipt?["action"]?.stringValue
            let effected = if case .object(let receipt)? = payload["receipt"], receipt["preview"] != .bool(true),
                receipt["resultClass"] == .string("succeeded"), case .object(let result)? = receipt["resultReceipt"],
                result["effects"] != .string("none"), result["execution"] != .string("not_run") { nonRead } else { false }
            var excluded: [String] = []
            if let since, event.ts < since { excluded.append("since") }
            if let turnID, !turnID.isEmpty, event.turnId != turnID { excluded.append("turn_id") }
            if let normalizedSessionFilter, event.sessionId != normalizedSessionFilter, !sessionTurnIDs.contains(event.turnId) {
                excluded.append("session_id")
            }
            if let kindFilter, !kind.lowercased().contains(kindFilter) { excluded.append("kind") }
            if let statusFilter, status.lowercased() != statusFilter { excluded.append("status") }
            if let nameFilter, kind != "tool.dispatch" || (nameFilter != (ToolNameAliases.appAction(ToolNameAliases.canonical(title))
                ?? title.lowercased()) && nameFilter != action?.lowercased()) { excluded.append("name") }
            if effectsOnly, !effected { excluded.append("effects_only") }
            func completes(_ ids: [String]) -> Bool { completedTurns == nil || ids.contains(event.turnId) }
            if excluded.isEmpty, !completes(completedIDs) { withoutOne["completed_turns", default: 0] += 1 }
            if excluded.count == 1 {
                let selection = switch excluded[0] {
                case "turn_id": call.completedWithoutTurn
                case "session_id": call.completedWithoutSession
                default: completedIDs
                }
                if completes(selection) { withoutOne[excluded[0], default: 0] += 1 }
            }
            guard excluded.isEmpty, completes(completedIDs) else { continue }
            matched += 1
            guard matched > offset, summaries.count < limit, !pageFull else { continue }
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
            if !fields.isEmpty, remainingPayloadBytes > 2 {
                var selected: [String: JSONValue] = [:]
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
                    if try redacted.serializedData(pretty: false).count <= remainingPayloadBytes,
                       case .object(let safe) = redacted {
                        selected = safe
                    } else {
                        truncated = true
                    }
                }
                let values = JSONValue.object(selected)
                remainingPayloadBytes = max(0, remainingPayloadBytes - (try values.serializedData(pretty: false).count))
                summary["payload"] = values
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
        call.summaries = summaries; call.matched = matched; call.withoutOne = withoutOne
    }

    private static func messageFacts(_ event: TurnTraceEvent) -> (receipt: [String: JSONValue], facts: [String: JSONValue], id: String)? {
        guard event.kind == "tool.dispatch", case .object(let payload) = event.payload, payload["phase"] == .string("end"),
              case .object(let receipt)? = payload["receipt"],
              case .object(let facts)? = receipt["resultReceipt"]?.objectValue?["message_facts"],
              case .string(let id)? = facts["id"] else { return nil }
        return (receipt, facts, id)
    }

    private func traceSummaryResponse(_ call: TraceSummaryCall, snapshot: TurnTraceRecentReader.Snapshot) throws -> JSONValue {
        let input = call.input, turn = call.turn, invocation = call.invocation, offset = call.offset, events = call.events
        let normalizedSessionFilter = call.normalizedSessionFilter, sessionTurnIDs = call.sessionTurnIDs, turnID = call.turnID
        let anchor = call.anchor, completedIDs = call.completedIDs, completedTurns = call.completedTurns, receiptView = call.receiptView
        let receiptID = call.receiptID, effectsOnly = call.effectsOnly
        var summaries = call.summaries
        let candidateIDs = Array(events.filter { event in
            TurnTraceEvent.isTerminalKind(event.kind) && (normalizedSessionFilter == nil || sessionTurnIDs.contains(event.turnId))
        }.reduce(into: [String]()) { ids, event in
            if event.turnId != "unknown", !ids.contains(event.turnId) { ids.append(event.turnId) }
        }.prefix(6))
        let missingTurn = turnID?.isEmpty == false && !events.contains { $0.turnId == turnID }
        let reads = summaries.compactMap { value -> (tool: String, input: [String: JSONValue], title: String)? in
            guard case .object(let row) = value, let id = row["turn_id"]?.stringValue else { return nil }
            return ("recent_trace_summary", ["turn_id": .string(id), "view": .string("receipts"), "session_id": row["session_id"] ?? .null], "Trace turn")
        } + (missingTurn ? candidateIDs.map { id in
            let session = events.first { $0.turnId == id && $0.sessionId != nil }?.sessionId
            return ("recent_trace_summary", ["turn_id": .string(id), "view": .string("receipts"), "session_id": session.map(JSONValue.string)
                ?? .null], "Trace turn")
        } : [])
        let refs: [JSONValue]
        let refNote: String
        do {
            refs = try AgentWorkspace.readReferences(workspace: ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: jobStore),
                reads, dataRoot: dataRoot)
            refNote = "Open an observed read_ref or candidate_turn_ref with app {item:ref}; its exact turn and session are bound server-side."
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
            "detail": missingTurn ? .string("No matching turn appeared in the scanned window. Use an exact candidate_turn_id.") : .null,
            "candidate_turn_ids": missingTurn ? .array(candidateIDs.map(JSONValue.string)) : .array([]),
            "candidate_turn_refs": missingTurn ? .array(refs.suffix(candidateIDs.count).filter { $0 != .null }) : .array([]),
            "read_ref_note": .string(refNote),
            "source": .string("detail"),
            "sources": .array([.string("detail")]),
            "scan_truncated": .bool(snapshot.limitReached),
            "unreadable_rows": .int(Int64(snapshot.unreadable)),
            "completed_turn_ids": .array(completedIDs.map(JSONValue.string)),
            "requested_completed_turns": completedTurns.map { .int(Int64($0)) } ?? .null,
            "shown_note": .string("shown is an action label, not evidence that the screen moved."),
            "scanned_count": .int(Int64(snapshot.events.count)),
            "session_id": (normalizedSessionFilter ?? call.currentSession).map(JSONValue.string) ?? .null,
            "scope": .string(normalizedSessionFilter != nil || call.ownSessionOnly
                ? "session" : "all: every conversation and the background life (rows with session_id null)"),
        ]
        if receiptView {
            response["order_note"] = .string("""
                Non-read actions first, then reads; newest first within each group. For recorded effects, read the id as receipt_id with fields:["receipt"].
                """)
        }
        if receiptID != nil, summaries.isEmpty {
            response["status"] = .string("unavailable")
            response["detail"] = .string(call.withoutOne.values.contains { $0 > 0 }
                ? "The receipt is retained, but another restriction excludes it; emptied_by names which."
                : !snapshot.completeSequences
                ? "The receipt was not found in incomplete retained evidence. Its absence and the operation's outcome are unknown; do not replay it."
                : "No retained dispatch receipt matches receipt_id. This does not establish the original operation's outcome; do not replay it.")
        }
        if effectsOnly {
            response["effects_note"] = .string("""
                Successful non-read actions, excluding previews and explicit no-effect results. Paired inner/app receipts can describe one action. \
                Dispatch success does not prove the effect still persists.
                """)
        }
        if call.matched == 0 {
            let readKind = completedTurns == nil && normalizedSessionFilter == nil && turnID?.isEmpty != false
            let filters: [(name: String, given: Bool, inRead: Bool)] = [
                ("since", call.since != nil, true), ("completed_turns", completedTurns != nil, false),
                ("turn_id", turnID?.isEmpty == false, call.kindFilter == TurnTraceEvent.dispatchSettledKind),
                ("session_id", normalizedSessionFilter != nil, true), ("kind", call.kindFilter != nil, readKind),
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
                next["session_id"] = normalizedSessionFilter.map(JSONValue.string)
                next["offset"] = .int(Int64(offset + count))
                next["before"] = anchor
                response["next_call"] = .object(["tool": .string("app"), "input": .object(["action": .string("trace.recent"), "args": .object(next)])])
            }
            var coverage = "Showing \(count) of \(call.matched) matches in the scanned window."
            if !snapshot.completeSequences { coverage += " The scan was incomplete." }
            if hasMore { coverage += " More matches remain. Follow next_call." }
            if response["emptied_by"] != nil {
                coverage += " emptied_by counts, for each restriction, the rows in this window that every other restriction lets through."
            }
            if call.matched == 0, let since = call.since {
                coverage += " Nothing matched since \(NativeTimestampFormat.localInstant(since.ISO8601Format(), in: .current)); "
                    + "without since the read covers the whole retained window."
            }
            if hasMore || !snapshot.completeSequences || offset > 0 {
                coverage += " Absence from this page proves nothing."
            }
            response["coverage"] = .object(["complete": .bool(snapshot.completeSequences), "note": .string(coverage)])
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

private final class TraceSummaryCall {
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
    var anchorDate: Date?
    var ownSessionOnly = false
    var currentSession: String?
    var sessionTurnIDs: Set<String> = []
    var events: [TurnTraceEvent] = []
    var witnesses: [TurnTraceEvent] = []
    var completedIDs: [String] = []
    var completedWithoutSession: [String] = []
    var completedWithoutTurn: [String] = []
    var anchor: JSONValue = .null
    var ranked: [(event: TurnTraceEvent, nonRead: Bool)] = []
    var summaries: [JSONValue] = []
    var matched = 0
    var withoutOne: [String: Int] = [:]

    init(turn: Turn, invocation: ChatToolInvocation, input: RecentTraceSummaryArgs) {
        self.turn = turn
        self.invocation = invocation
        self.input = input
    }
}
