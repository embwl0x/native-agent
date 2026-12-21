import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Why.swift` | Read checked explanation evidence and disclose it at its permitted scope |

extension NativeCognitionRuntime {
    private static func whyEvents(dataRoot: URL, session: String, wanted: String?) async throws -> (events: [TurnTraceEvent], traceGaps: [JSONValue]) {
        let reader = TurnTraceRecentReader(dataRootOverride: dataRoot)
        let now = Date()
        let kinds = ["turn.accepted", "mind.why"] + Array(TurnTraceEvent.terminalKinds)
        var events: [TurnTraceEvent] = []
        var traceGaps: [JSONValue] = []
        for offset in 0..<2 {
            guard let day = TurnTracePersistLane.dayCalendar.date(byAdding: .day, value: -offset, to: now) else {
                throw PersistenceCoreError.ioFailure("Could not resolve the record day.")
            }
            let snapshot = try await reader.read(now: day, kinds: kinds, sessionID: session,
                includeFirstRetainedAt: false, includeUnreadableScope: true)
            if snapshot.limitReached, let wanted, !wanted.isEmpty,
               let bounds = TurnTracePersistLane.dayCalendar.dateInterval(of: .day, for: day) {
                let exact = try await reader.read(now: bounds.end.addingTimeInterval(-0.001), since: bounds.start,
                    trace: wanted, kinds: kinds, sessionID: session, includeFirstRetainedAt: false)
                events += snapshot.events.filter { $0.turnId != wanted } + exact.events
            } else { events += snapshot.events }
            if snapshot.limitReached || snapshot.unreadable > 0 {
                traceGaps.append(.object([
                    "source": .string("detail"),
                    "day": .string(TurnTracePersistLane.dayString(from: day)),
                    "limit_reached": .bool(snapshot.limitReached),
                    "unreadable_rows": .int(Int64(snapshot.unreadable)),
                    "detail": .string(
                        "These gaps may hide other records; their turn ids cannot be established. They do not invalidate the rows read for a known turn."),
                ]))
            }
        }
        return (events.sorted { $0.ts > $1.ts }, traceGaps)
    }

    private static func whyGap(turn: String, events: [TurnTraceEvent], whyAvailable: (TurnTraceEvent) -> Bool) -> JSONValue? {
        var missing: [String] = []
        if !events.contains(where: { TurnTraceEvent.isTerminalKind($0.kind) }) { missing.append("terminal") }
        let why = events.filter { $0.kind == "mind.why" }
        if why.isEmpty { missing.append("mind.why") }
        for event in why where !whyAvailable(event) {
            let label: String
            if let lane = whyLane(event.payload) { label = "mind.why." + lane }
            else { label = "mind.why" }
            if !missing.contains(label) { missing.append(label) }
        }
        guard !missing.isEmpty else { return nil }
        return .object([
            "turn": .string(turn), "missing": .array(missing.map(JSONValue.string)),
            "detail": .string("""
                Some evidence is unavailable for this turn in the retained conversation trace: \(missing.joined(separator: ", ")). Evidence may be unreadable, \
                may still arrive, may not have been emitted or retained, or may be withheld by current disclosure. This does not establish the turn's outcome.
                """),
        ])
    }

    private static func whyLane(_ payload: JSONValue) -> String? {
        guard case .object(let fields) = payload,
              case .string(let lane)? = fields["lane"],
              ["cue", "memory", "outreach", "interpretation"].contains(lane) else { return nil }
        return lane
    }

    private static func whyEvidence(_ payload: JSONValue) -> (lane: String, sources: Set<String>)? {
        guard let lane = whyLane(payload) else { return nil }
        var sources: Set<String> = []
        func collect(_ value: JSONValue) -> Bool {
            switch value {
            case .object(let object):
                guard object["_truncated"] == nil else { return false }
                if object["atom"] != nil, object["source"] == nil { return false }
                if case .string(let source)? = object["source"] { sources.insert(source) }
                return object.values.allSatisfy(collect)
            case .array(let values): return values.allSatisfy(collect)
            default: return true
            }
        }
        guard collect(payload) else { return nil }
        return (lane, sources)
    }

    public func why(turn wantedTurn: String?, callerTurn turn: Turn) async -> JSONValue {
        guard let caller = turn.runtime,
              let session = turn.verifiedSessionID,
              !session.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !caller.surface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .object(["status": .string("unavailable"),
                            "detail": .string("This read needs a verified conversation.")])
        }
        let envelope = TurnEnvelope.current(turn: turn, surface: caller.surface)
        let surface = MemoryRecordDisclosurePolicy.canonicalSurface(
            envelope.agent == nil ? envelope.replyRoute.surface : "bridge")
        let destination = envelope.replyRoute.destinationId
        let thread = envelope.replyRoute.threadId
        let wanted = wantedTurn?.trimmingCharacters(in: .whitespacesAndNewlines)
        let traced: [TurnTraceEvent]
        let traceGaps: [JSONValue]
        do {
            (traced, traceGaps) = try await Self.whyEvents(dataRoot: dataRoot, session: session, wanted: wanted)
        } catch {
            return .object(["status": .string("unavailable"), "detail": .string(error.localizedDescription)])
        }
        let events = traced.filter {
            $0.sessionId == session && $0.surface == caller.surface
                && $0.destinationId == destination && $0.threadId == thread
        }
        let byTurn = Dictionary(grouping: events, by: \.turnId)
        var recent: [String] = []
        for event in events where event.kind == "mind.why" && !recent.contains(event.turnId) {
            recent.append(event.turnId)
            if recent.count == 5 { break }
        }
        let completed = events.first {
            guard $0.kind == "turn.terminal", $0.turnId != turn.id,
                  case .object(let payload) = $0.payload else { return false }
            return payload["status"] == .string("completed")
        }
        let target = (wanted?.isEmpty == false ? wanted : nil) ?? completed?.turnId
        var rows: [(event: TurnTraceEvent, payload: JSONValue, lane: String)] = []
        if let target {
            for event in events where event.kind == "mind.why" && event.turnId == target {
                if let disclosed = await disclosedWhyPayload(event.payload, surface: surface) {
                    rows.append((event, disclosed.payload, disclosed.lane))
                }
            }
        }
        var gaps: [JSONValue] = []
        for (id, recorded) in byTurn.sorted(by: { $0.key < $1.key }) where id != turn.id && id != target {
            if let gap = Self.whyGap(turn: id, events: recorded, whyAvailable: {
                Self.whyEvidence($0.payload) != nil
            }) {
                gaps.append(gap)
            }
        }
        var out: [String: JSONValue] = [
            "status": .string("ok"),
            "recent_turns": .array(recent.map(JSONValue.string)),
            "trace_gaps": .array(traceGaps),
        ]
        if let target {
            let recorded = events.filter { $0.turnId == target }
            let gap = Self.whyGap(turn: target, events: recorded, whyAvailable: { event in
                rows.contains { $0.event == event }
            })
            if let gap { gaps.append(gap) }
            out["turn"] = .string(target)
            out["selection"] = .string(wanted?.isEmpty == false ? "requested" : "latest_recorded_completed")
            out["record_status"] = .string(recorded.isEmpty ? "unrecorded" : gap == nil ? "recorded" : "incomplete")
            out["detail"] = .string(rows.isEmpty
                ? """
                    No currently disclosable why record is available for turn \(target) in the retained conversation trace. This does not establish that none \
                    was produced; it may still arrive.
                    """
                : "Why it surfaced on turn \(target), from its recorded evidence. Any missing evidence is named separately in turn_gaps and trace_gaps.")
        } else {
            out["record_status"] = .string("unrecorded")
            out["detail"] = .string("""
                No completed turn can be established from the retained records in this conversation. Pass turn explicitly to read the evidence available for \
                it. This does not establish that no turn completed.
                """)
        }
        for row in rows where out[row.lane] == nil {
            out[row.lane] = row.payload
            out["at"] = out["at"] ?? .string(ISO8601DateFormatter().string(from: row.event.ts))
        }
        out["turn_gaps"] = .array(gaps)
        return .object(out)
    }

    private func disclosedWhyPayload(_ payload: JSONValue, surface: String) async -> (lane: String, payload: JSONValue)? {
        guard let evidence = Self.whyEvidence(payload) else { return nil }
        if evidence.lane != "memory",
           MemoryRecordDisclosurePolicy.classify(
            personaID: nil, status: nil, lifecycle: nil, tags: nil, metadata: nil
           )?.permits(surface: surface, personaID: nil) != true { return nil }
        let memory = MemoryStore.resolvedOwner(dataRoot: dataRoot)
        var unreadable: Set<String> = []
        for source in evidence.sources where source.hasPrefix("memory:") {
            let id = String(source.dropFirst(7))
            if (try? await memory.readMemoryRecord(id: id, surface: surface)) == nil { unreadable.insert(source) }
        }
        if evidence.lane != "memory", !unreadable.isEmpty { return nil }
        func redactGapText(_ value: JSONValue) -> JSONValue {
            switch value {
            case .object(var object):
                if case .string(let source)? = object["source"], source.hasPrefix("gap:") {
                    object.removeValue(forKey: "text")
                    object["text_withheld"] = .bool(true)
                }
                if case .string(let source)? = object["source"], unreadable.contains(source) {
                    object.removeValue(forKey: "source")
                    object.removeValue(forKey: "atom")
                    object["record_withheld"] = .string("not readable here now")
                }
                return .object(object.mapValues(redactGapText))
            case .array(let values): return .array(values.map(redactGapText))
            default: return value
            }
        }
        return (evidence.lane, redactGapText(payload))
    }
}
