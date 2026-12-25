import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Why.swift` | Read checked explanation evidence and disclose it at its permitted scope |

extension NativeCognitionRuntime {
    private static func whyEvents(dataRoot: URL, session: String, wanted: String?) async throws -> (events: [TurnTraceEvent], traceGaps: [WhyTraceGap]) {
        let reader = TurnTraceRecentReader(dataRootOverride: dataRoot)
        let now = Date()
        let kinds = ["turn.accepted", "mind.why"] + Array(TurnTraceEvent.terminalKinds)
        var events: [TurnTraceEvent] = []
        var traceGaps: [WhyTraceGap] = []
        for offset in 0..<2 {
            guard let day = TurnTracePersistLane.dayCalendar.date(byAdding: .day, value: -offset, to: now) else {
                throw PersistenceCoreError.ioFailure("Could not resolve the record day.")
            }
            let snapshot = try await reader.read(now: day, kinds: kinds, sessionID: session,
                includeFirstRetainedAt: false, includeUnreadableScope: true)
            if snapshot.limitReached, let wanted,
               let bounds = TurnTracePersistLane.dayCalendar.dateInterval(of: .day, for: day) {
                let exact = try await reader.read(now: bounds.end.addingTimeInterval(-0.001), since: bounds.start,
                    trace: wanted, kinds: kinds, sessionID: session, includeFirstRetainedAt: false)
                events += snapshot.events.filter { $0.turnId != wanted } + exact.events
            } else { events += snapshot.events }
            if snapshot.limitReached || snapshot.unreadable > 0 {
                traceGaps.append(WhyTraceGap(day: TurnTracePersistLane.dayString(from: day), limitReached: snapshot.limitReached,
                    unreadableRows: snapshot.unreadable))
            }
        }
        return (events.sorted { $0.ts > $1.ts }, traceGaps)
    }

    private static func whyGap(turn: String, events: [TurnTraceEvent], whyAvailable: (TurnTraceEvent) -> Bool) -> WhyTurnGap? {
        var missing: [String] = []
        if !events.contains(where: { TurnTraceEvent.isTerminalKind($0.kind) }) { missing.append("terminal") }
        let why = events.filter { $0.kind == "mind.why" }
        if why.isEmpty { missing.append("mind.why") }
        for event in why where !whyAvailable(event) {
            let label = whyLane(event.payload).map { "mind.why." + $0 } ?? "mind.why"
            if !missing.contains(label) { missing.append(label) }
        }
        return missing.isEmpty ? nil : WhyTurnGap(turn: turn, missing: missing)
    }

    private static func whyLane(_ payload: JSONValue) -> String? {
        guard let lane = payload.objectValue?["lane"]?.stringValue,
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

    public func why(turn wantedTurn: String?, callerTurn turn: Turn) async throws -> QuietMindOutcome {
        guard let caller = turn.runtime,
              let session = turn.verifiedSessionID,
              session.trimmedNonEmpty != nil, caller.surface.trimmedNonEmpty != nil else {
            return (false, "This read needs a verified conversation.", ["status": .string("unavailable")])
        }
        let envelope = TurnEnvelope.current(turn: turn, surface: caller.surface)
        let route = envelope.replyRoute
        let surface = MemoryRecordDisclosurePolicy.canonicalSurface(envelope.agent == nil ? route.surface : "bridge")
        let wanted = wantedTurn.trimmedNonEmpty
        let traced: [TurnTraceEvent]
        let traceGaps: [WhyTraceGap]
        do { (traced, traceGaps) = try await Self.whyEvents(dataRoot: dataRoot, session: session, wanted: wanted) }
        catch { return (false, error.localizedDescription, ["status": .string("unavailable")]) }
        let events = traced.filter {
            $0.sessionId == session && $0.surface == caller.surface
                && $0.destinationId == route.destinationId && $0.threadId == route.threadId
        }
        let byTurn = Dictionary(grouping: events, by: \.turnId)
        var recent: [String] = []
        for event in events where event.kind == "mind.why" && !recent.contains(event.turnId) {
            recent.append(event.turnId)
            if recent.count == 5 { break }
        }
        let target = wanted ?? events.first {
            $0.kind == "turn.terminal" && $0.turnId != turn.id && $0.payload.objectValue?["status"] == .string("completed")
        }?.turnId
        var rows: [(event: TurnTraceEvent, payload: JSONValue, lane: String)] = []
        let recorded = target.flatMap { byTurn[$0] } ?? []
        for event in recorded where event.kind == "mind.why" {
            if let disclosed = await disclosedWhyPayload(event.payload, surface: surface) {
                rows.append((event, disclosed.payload, disclosed.lane))
            }
        }
        var gaps = byTurn.compactMap { id, events -> WhyTurnGap? in
            guard id != turn.id, id != target else { return nil }
            return Self.whyGap(turn: id, events: events) { Self.whyEvidence($0.payload) != nil }
        }.sorted { $0.turn < $1.turn }
        let recordStatus: String
        var detail: String
        if let target {
            let gap = Self.whyGap(turn: target, events: recorded) { event in rows.contains { $0.event == event } }
            if let gap { gaps.append(gap) }
            recordStatus = recorded.isEmpty ? "unrecorded" : gap == nil ? "recorded" : "incomplete"
            detail = rows.isEmpty ? "I have no evidence I can show for this turn yet." : "Here’s what came to mind."
        } else {
            recordStatus = "unrecorded"
            detail = "I can’t identify a completed turn here. Give me a turn ID to check."
        }
        if !gaps.isEmpty {
            detail += " Missing evidence may be late, unreadable, withheld or absent from the record. I can’t infer a turn’s outcome from a gap."
        }
        if !traceGaps.isEmpty {
            detail += " Gaps in a day’s record may hide other turns. They leave the evidence shown here intact."
        }
        func lane(_ name: String) -> JSONValue? { rows.first { $0.lane == name }?.payload }
        return try WhyAnswer(detail: detail, turn: target,
            selection: target.map { _ in wanted != nil ? "requested" : "latest_recorded_completed" },
            recordStatus: recordStatus, at: rows.first.map { NativeTimestampFormat.plainZulu($0.event.ts) },
            memory: lane("memory"), cue: lane("cue"), outreach: lane("outreach"), interpretation: lane("interpretation"),
            week: await Self.recallWeek(dataRoot: dataRoot), recentTurns: recent, turnGaps: gaps, traceGaps: traceGaps).outcome()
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

struct WhyAnswer: DoorAnswer {
    let detail: String
    let turn: String?
    let selection: String?
    let recordStatus: String
    let at: String?
    let memory: JSONValue?
    let cue: JSONValue?
    let outreach: JSONValue?
    let interpretation: JSONValue?
    let week: RecallWeek
    let recentTurns: [String]
    let turnGaps: [WhyTurnGap]
    let traceGaps: [WhyTraceGap]
}

struct WhyTurnGap: Codable, Sendable {
    let turn: String
    let missing: [String]
}

struct WhyTraceGap: Codable, Sendable {
    let day: String
    let limitReached: Bool
    let unreadableRows: Int
}
