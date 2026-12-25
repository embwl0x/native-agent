import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnTraceRecentReader.swift` | Recent trace queries, turn and timestamp bounds before selection, and bounded session summaries |

public struct TurnTraceRecentReader: Sendable {
    public static let maxRows = 2_000

    public struct Snapshot: Sendable {
        public let events: [TurnTraceEvent]
        public let unreadable: Int
        public let limitReached: Bool
        public let firstRetainedAt: Date?
        public var completeSequences: Bool { !limitReached && unreadable == 0 }

        public init(events: [TurnTraceEvent], unreadable: Int = 0, limitReached: Bool = false,
                    firstRetainedAt: Date? = nil) {
            self.events = events
            self.unreadable = unreadable
            self.limitReached = limitReached
            self.firstRetainedAt = firstRetainedAt
        }
    }

    private let lane: TurnTracePersistLane
    private let rowLimit: Int

    public init(dataRootOverride: URL? = nil, rowLimit: Int = TurnTraceRecentReader.maxRows) {
        self.lane = TurnTracePersistLane(dataRootOverride: dataRootOverride)
        self.rowLimit = max(1, rowLimit)
    }

    package func scan<Found: Sendable>(now: Date, since: Date?, turns: [String]? = nil, kinds: [String]? = nil, kindContains: String? = nil,
                                       sessionID: String?, into found: Found,
                                       _ visit: @Sendable (inout Found, TurnTraceEvent) throws -> Bool) async throws
        -> (found: Found, scanned: Int, unreadable: Int) {
        var query = ExperienceStore.DetailQuery(sources: [TurnTracePersistLane.source], subjects: turns.map { $0.map { $0 == "unknown" ? "" : $0 } },
            kinds: kinds, from: since, through: now)
        query.kindContains = kindContains
        query.conversation = sessionID
        return try await lane.store.visitDetails(query, into: (found: found, scanned: 0, unreadable: 0)) { scan, detail in
            scan.scanned += 1
            guard let event = TurnTraceEvent(detail: detail) else {
                scan.unreadable += 1
                return true
            }
            return try visit(&scan.found, event)
        }
    }

    public func read(now: Date = Date(), throughNow: Bool = false, history: Bool = false, since: Date? = nil,
                     trace: String? = nil, kinds: [String]? = nil, kindContains: String? = nil, receipts: Set<String>? = nil, messages: Set<String>? = nil,
                     sessionID: String? = nil, includeFirstRetainedAt: Bool = true, includeUnreadableScope: Bool = false) async throws -> Snapshot {
        if let trace, NativeAgentChatSessionID.normalizedPathComponent(trace) != trace {
            throw PersistenceCoreError.ioFailure("trace must name a turn id in the record.")
        }
        let limit: Int? = since == nil || messages != nil ? rowLimit : nil
        let calendar = TurnTracePersistLane.dayCalendar
        let from = since ?? (history || trace != nil ? nil : calendar.startOfDay(for: now))
        var through = now
        if limit != nil && !throughNow {
            guard let dayEnd = calendar.dateInterval(of: .day, for: now)?.end else {
                throw PersistenceCoreError.ioFailure("Could not resolve the record day containing \(now).")
            }
            through = dayEnd.addingTimeInterval(-0.001)
        }
        let subjects = trace.map { [$0 == "unknown" ? "" : $0] }
        var query = ExperienceStore.DetailQuery(subjects: subjects, kinds: kinds, from: from, through: through, limit: limit,
                                                newestFirst: limit != nil)
        query.kindContains = kindContains
        query.closingDispatchIDs = receipts
        query.dispatchMessageIDs = messages
        query.conversation = sessionID
        query.includeUnreadableScope = includeUnreadableScope
        let read = try await lane.events(query)
        var firstRetainedAt: Date?
        if includeFirstRetainedAt {
            var firstQuery = ExperienceStore.DetailQuery(through: now, limit: 1)
            firstQuery.conversation = sessionID
            firstRetainedAt = try await lane.events(firstQuery).events.first?.ts
        }
        let ordered = limit == nil ? read.events : Array(read.events.reversed())
        return Snapshot(events: ordered, unreadable: read.unreadable,
                        limitReached: limit.map { read.events.count + read.unreadable >= $0 } ?? false,
                        firstRetainedAt: firstRetainedAt)
    }

    @concurrent public func traceEvidence(now: Date = Date(), kinds: [String]? = nil,
                                          includeFirstRetainedAt: Bool = true) async throws -> (rows: [JSONValue], turns: Snapshot) {
        let turns = try await read(now: now, history: true, kinds: kinds, includeFirstRetainedAt: includeFirstRetainedAt)
        var rows: [JSONValue] = []
        for event in turns.events {
            guard !event.diagnostic.isEmpty || ["llm.call", "provider.noReply", "tool.dispatch"].contains(event.kind) else { continue }
            guard case .object(var payload) = event.payload else {
                throw PersistenceCoreError.ioFailure("The \(event.kind) detail has no object payload.")
            }
            if event.kind == "tool.dispatch", payload["phase"] != .string("end"), event.diagnostic.isEmpty { continue }
            payload.removeValue(forKey: TurnTraceEvent.calledKey)
            payload["turnId"] = .string(event.turnId)
            let title: String
            if let value = event.diagnostic["title"]?.stringValue { title = value }
            else if case .string(let value)? = payload[event.kind == "tool.dispatch" ? "name" : event.kind == "llm.call" ? "model"
                : "provider"] { title = value }
            else { title = event.kind }
            let id: String
            if let value = event.diagnostic["id"]?.stringValue { id = value }
            else if event.kind == "tool.dispatch", case .object(let receipt)? = payload["receipt"],
               case .string(let receiptID)? = receipt["id"] { id = receiptID }
            else {
                id = SHA256Hex.of(try event.jsonRow.serializedData(pretty: false))
            }
            rows.append(.object([
                "id": .string(id), "kind": .string(event.kind), "title": .string(title),
                "status": event.diagnostic["status"] ?? payload["status"] ?? .string(event.kind == "provider.noReply" ? "failed" : event.kind == "llm.call"
                    ? "unknown" : "ok"),
                "createdAt": event.diagnostic["createdAt"] ?? .string(event.ts.formatted(TurnTraceEvent.fractionalISO8601)),
                "payload": .object(payload),
            ]))
        }
        var dated: [(row: JSONValue, date: Date, index: Int)] = []
        for (index, row) in rows.enumerated() {
            guard case .object(let object) = row, case .string(let raw)? = object["createdAt"],
                  let date = TurnTraceEvent.parseISO8601(raw) else {
                throw PersistenceCoreError.ioFailure("A recorded receipt has no readable createdAt.")
            }
            dated.append((row, date, index))
        }
        dated.sort { $0.date == $1.date ? $0.index < $1.index : $0.date < $1.date }
        return (dated.map(\.row), turns)
    }

    @concurrent public func usage(since: Date, now: Date = Date(), by: String = "model", turn: String? = nil,
                                  limit: Int? = nil, session: String? = nil) async throws -> (status: String, usage: UsageAnswer) {
        let snapshot = try await read(now: now, since: since, trace: turn, kinds: ["llm.call"], sessionID: session,
                                      includeFirstRetainedAt: session == nil)
        var totals = UsageGroup()
        var groups: [String: UsageGroup] = [:]
        for event in snapshot.events where event.kind == "llm.call" {
            guard case .object(let payload) = event.payload else {
                throw PersistenceCoreError.ioFailure("Damaged usage evidence: a model call has no readable payload.")
            }
            let date = event.ts
            let key: String
            if by == "day" { key = TurnTracePersistLane.dayString(from: date) }
            else if by == "turn" { key = event.turnId.isEmpty ? "unknown" : event.turnId }
            else if by == "purpose", payload["surface"] == .string("bot"), payload["purpose"] == .string("other") { key = "helper" }
            else if case .string(let value)? = payload[by], !value.isEmpty { key = value }
            else { key = "unknown" }
            try groups[key, default: UsageGroup()].add(payload, at: date)
            try totals.add(payload, at: date)
        }
        let incomplete = snapshot.unreadable > 0 || snapshot.limitReached
        let ordered = by == "turn" || limit != nil
            ? groups.sorted { ($0.value.latest, $0.key) > ($1.value.latest, $1.key) }
            : groups.sorted { $0.key < $1.key }
        let shown = limit.map { Array(ordered.prefix($0)) } ?? ordered
        return (incomplete ? "incomplete" : totals.calls == 0 ? "unmeasured" : "ok", UsageAnswer(
            totals: totals.counts(), by: by,
            groups: shown.map { key, values in values.counts(key, dated: by == "turn") },
            groupsOmitted: ordered.count - shown.count,
            since: NativeTimestampFormat.fractionalZulu(since), until: NativeTimestampFormat.fractionalZulu(now),
            firstRetainedDetailAt: snapshot.firstRetainedAt.map { NativeTimestampFormat.fractionalZulu($0) },
            unreadableDetails: snapshot.unreadable, limitReached: snapshot.limitReached,
            coverage: "Retained model calls only. Missing fields count unreported measurements. A reported zero counts.",
            measurement: """
                Sums stay within each unit. Cache lifetimes overlap writes and creation. OpenRouter credits cover only costs_reported calls, \
                may exclude upstream charges on your own key and are omitted if the sum cannot be expressed exactly.
                """))
    }
}
