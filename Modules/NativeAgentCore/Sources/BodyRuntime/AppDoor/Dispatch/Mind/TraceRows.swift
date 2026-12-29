import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
import MindCore
import SenseCore
// Blueprint: | `TraceRows.swift` | The rows one trace read gives, filtered and written newest first as events are handed to it, and what emptied it; a page of receipts is the agent's own acts, with what the body did by itself counted beside it |

struct TraceRows: Sendable {
    struct Message: Sendable {
        let receipt: [String: JSONValue]
        let facts: [String: JSONValue]
        let id: String
    }

    private struct Entry: Sendable {
        let event: TurnTraceEvent
        let payload: [String: JSONValue]
        var receipt: [String: JSONValue]? { payload["receipt"]?.objectValue }
        var title: String { payload["name"]?.stringValue ?? payload["tool"]?.stringValue ?? payload["model"]?.stringValue ?? "" }
    }

    private struct Written: Sendable {
        let row: TraceRow
        var at: Date? = nil
        let fieldBytes, bytes: Int
    }

    private let root: URL
    private var standings: [String: String]?
    private(set) var unreadableStandings = false
    private var selected: [String: [(entry: Entry, acting: Bool)]] = [:]
    private(set) var unresolved = 0
    var matches: Int { matched - unresolved }
    private let turn: Turn
    private let reach: Reach
    private let receiptIDs: [String]?
    private let turnID, kind, status, name: String?
    private let since: Date?
    private let effectsOnly, receiptView: Bool
    private let fields: [String]
    var showsReceipt: Bool { receiptView || fields.isEmpty || fields.contains("receipt") }
    private let offset, limit: Int
    private let session: String?
    private let completed: Set<String>?
    private var witnesses: [String: [(at: Date, message: Message)]] = [:]
    private var acts = 0, reads: [Written] = [], readBytes = 0
    private var fieldBytes = 0, rowBytes = 0
    private(set) var full = false
    private(set) var rows: [TraceRow] = []
    private(set) var matched = 0
    private(set) var withoutOne: [String: Int] = [:]
    private(set) var byItself = 0, ticks = 0
    private(set) var shown: ClosedRange<Date>?
    private(set) var sawTurn = false

    init(root: URL, turn: Turn, reach: Reach, receiptIDs: [String]?, turnID: String?, kind: String?, status: String?, name: String?, since: Date?,
         effectsOnly: Bool, receiptView: Bool, fields: [String], offset: Int, limit: Int, session: String?, completed: [String]?) {
        self.root = root
        (self.turn, self.reach, self.receiptIDs, self.turnID) = (turn, reach, receiptIDs, turnID)
        (self.kind, self.status, self.name, self.since) = (kind, status, name, since)
        (self.effectsOnly, self.receiptView, self.fields) = (effectsOnly, receiptView, fields)
        (self.offset, self.limit, self.session, self.completed) = (offset, limit, session, completed.map(Set.init))
    }

    static func message(_ event: TurnTraceEvent) -> Message? {
        event.payload.objectValue.flatMap { message(kind: event.kind, payload: $0) }
    }

    private static func message(kind: String, payload: [String: JSONValue]) -> Message? {
        guard kind == "tool.dispatch", payload["phase"] == .string("end"), case .object(let receipt)? = payload["receipt"],
              let result = receipt["resultReceipt"]?.objectValue,
              case .object(let facts)? = result["message_facts"] ?? result["result"]?.objectValue?["message_facts"],
              case .string(let id)? = facts["id"] else { return nil }
        return Message(receipt: receipt, facts: facts, id: id)
    }

    mutating func witness(_ events: [TurnTraceEvent]) {
        for event in events.sorted(by: { $0.ts > $1.ts }) {
            if let message = Self.message(event) { witnesses[message.id, default: []].append((event.ts, message)) }
        }
    }

    mutating func take(_ event: TurnTraceEvent) throws -> Bool {
        if let session, event.sessionId != session { return true }
        if let turnID, event.turnId == turnID { sawTurn = true }
        let payload = event.payload.objectValue ?? [:]
        let message = showsReceipt ? Self.message(kind: event.kind, payload: payload) : nil
        defer { if let message { witnesses[message.id, default: []].append((event.ts, message)) } }
        let ended = event.kind == "tool.dispatch" && payload["phase"] == .string("end")
        if receiptView, !ended { return true }
        var excluded: [String] = []
        if let since, event.ts < since { excluded.append("since") }
        if let turnID, event.turnId != turnID { excluded.append("turn_id") }
        if let kind, !event.kind.lowercased().contains(kind) { excluded.append("kind") }
        if let status, !Self.statuses(payload).contains(status) { excluded.append("status") }
        if let name, event.kind != "tool.dispatch" || !Self.named(name, in: payload) { excluded.append("name") }
        if effectsOnly {
            let receipt = payload["receipt"]?.objectValue, did = Self.did(receipt)
            if did == nil || did == .looked || receipt?["preview"] == .bool(true) || receipt.flatMap({ ActCame(in: $0) })?.to != .done { excluded.append("effects_only") }
        }
        if let completed, !completed.contains(event.turnId) {
            if excluded.isEmpty { withoutOne["completed_turns", default: 0] += 1 }
            return true
        }
        if excluded.count == 1 { withoutOne[excluded[0], default: 0] += 1 }
        guard excluded.isEmpty else { return true }
        if receiptView, receiptIDs == nil, turnID == nil, name == nil, payload["automaticOrigin"] != nil {
            byItself += 1
            return true
        }
        if event.kind == "stream.tick", kind == nil, receiptIDs == nil, !reach.isCode {
            ticks += 1
            return true
        }
        let acting = receiptView ? try didAct(payload) : false
        let entry = Entry(event: event, payload: payload)
        if receiptIDs != nil {
            guard ended, let id = entry.receipt?["id"]?.stringValue else { return true }
            selected[id, default: []].append((entry, acting))
            return true
        }
        return try include(entry, acting: acting, message: message)
    }

    private mutating func include(_ entry: Entry, acting: Bool, message: Message?) throws -> Bool {
        matched += 1
        if receiptView {
            if acting { acts += 1 }
            guard !full, rows.count < limit else {
                reads = []
                return true
            }
            if acting {
                if acts > offset {
                    let row = try written(entry, message: message)
                    add(row)
                }
            } else if reads.count - offset < limit, readBytes <= reach.bytes(24 * 1024) {
                let read = try written(entry, message: message)
                if reads.count >= offset { readBytes += max(read.bytes, read.fieldBytes) }
                reads.append(read)
            }
            return true
        }
        guard matched > offset, !full else { return true }
        guard rows.count < limit else { return !reach.isCode }
        let row = try written(entry, message: message)
        add(row)
        return !(full && reach.isCode)
    }

    mutating func finish() throws {
        if receiptIDs != nil {
            for match in selected.values.joined().sorted(by: { $0.entry.event.ts > $1.entry.event.ts }) {
                _ = try include(match.entry, acting: match.acting, message: showsReceipt ? Self.message(match.entry.event) : nil)
            }
        }
        for read in reads.dropFirst(max(0, offset - acts)) {
            guard rows.count < limit, !full else { break }
            add(read)
        }
        reads = []
        if receiptView, let receiptIDs, receiptIDs.count > 1 {
            for id in receiptIDs where selected[id] == nil {
                matched += 1
                unresolved += 1
                guard matched > offset, rows.count < limit, !full else { continue }
                let row = TraceRow(id: id, turnID: "unknown", sessionID: nil, at: nil, line: "missing in this selection",
                    kind: "tool.dispatch", title: "", status: "unavailable", surface: nil, payloadKeys: [], receipt: nil,
                    payload: nil, payloadTruncated: nil)
                let bytes = try JSONValue.object(TraceReceipt(row).fields()).serializedData(pretty: false).count
                add(Written(row: row, fieldBytes: 0, bytes: bytes))
            }
        }
        guard !full || !rows.isEmpty else {
            throw ToolFailureError("One trace event exceeds the page budget. Narrow the requested fields or event filters.", effects: .none)
        }
    }

    private static func named(_ name: String, in payload: [String: JSONValue]) -> Bool {
        if payload["receipt"]?.objectValue?["action"]?.stringValue?.lowercased() == name { return true }
        let title = payload["name"]?.stringValue ?? payload["tool"]?.stringValue ?? payload["model"]?.stringValue ?? ""
        return name == (ToolNameAliases.appAction(ToolNameAliases.canonical(title)) ?? title.lowercased())
    }

    private static func statuses(_ payload: [String: JSONValue]) -> [String] {
        let receipt = payload["receipt"]?.objectValue
        let verdict = receipt?["resultClass"]?.stringValue.flatMap(ChatToolOutcome.ExactResultClass.init(rawValue:))
        return [payload["status"], receipt?["status"], receipt?["resultReceipt"]?.objectValue?["status"]].compactMap { $0?.stringValue?.lowercased() }
            .filter { $0 != "failed" || verdict?.isFailure != true || verdict == .failed } + [verdict?.rawValue].compactMap(\.self)
    }

    private static func did(_ receipt: [String: JSONValue]?) -> ActDid? {
        receipt.flatMap { ActDid(in: $0) } ?? receipt?["resultReceipt"]?.objectValue.flatMap { ActDid(in: $0) }
    }

    private func didAct(_ payload: [String: JSONValue]) throws -> Bool {
        let receipt = payload["receipt"]?.objectValue ?? [:]
        if let did = Self.did(receipt) { return did != .looked }
        let action = receipt["action"]?.stringValue ?? payload["name"]?.stringValue ?? payload["tool"]?.stringValue ?? ""
        let arguments = payload["args"]?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) }
        let args = arguments?.objectValue ?? [:]
        let policy = try AppActionBinding.action(input: ["action": .string(action), "args": args["args"] ?? .object(args)], turn: turn)
        return policy?.read == false && (arguments != nil || policy?.readWhen.isEmpty == true)
    }

    private func withLaterFacts(_ message: Message, at: Date) -> JSONValue? {
        var later: [JSONValue] = []
        for key in ["accepted", "departure", "reached", "read"] {
            guard let witness = witnesses[message.id]?.first(where: { witness in
                      guard witness.at > at, let fact = witness.message.facts[key]?.objectValue,
                            let state = fact["state"], state != .string("unknown") else { return false }
                      if key == "reached", state == .string("observed") {
                          return AgentConversationExchange.reachedRecipient(fact)
                      }
                      return true
                  }),
                  witness.message.facts[key] != message.facts[key], case .object(var fact)? = witness.message.facts[key] else { continue }
            fact["fact"] = .string(key)
            fact["at"] = .string(witness.at.ISO8601Format())
            fact["receipt_id"] = witness.message.receipt["id"]
            later.append(.object(fact))
        }
        if let now = standings?[message.id], message.facts["standing"] != .string(now) {
            later.append(.object(["fact": .string("standing"), "id": .string(message.id), "now": .string(now)]))
        }
        guard !later.isEmpty else { return nil }
        var receipt = message.receipt
        receipt["later_facts"] = TurnTraceRedactor.redactValue(.array(later))
        return .object(receipt)
    }

    private mutating func add(_ written: Written) {
        guard fieldBytes + written.fieldBytes <= reach.bytes(8 * 1024), rowBytes + written.bytes <= reach.bytes(24 * 1024) else {
            full = true
            return
        }
        fieldBytes += written.fieldBytes
        rowBytes += written.bytes
        rows.append(written.row)
        if let at = written.at { shown = min(shown?.lowerBound ?? at, at)...max(shown?.upperBound ?? at, at) }
    }

    private mutating func written(_ entry: Entry, message: Message?) throws -> Written {
        let receipt = entry.receipt, status = entry.payload["status"]?.stringValue ?? ""
        var payload = TurnTracePersistLane.withoutCalled(entry.payload)
        if let message {
            if standings == nil, !unreadableStandings {
                do { standings = try AgentMessageStanding.words(in: session, root: root) }
                catch { unreadableStandings = true }
            }
            if let told = withLaterFacts(message, at: entry.event.ts) { payload["receipt"] = told }
        }
        var fieldBytes = 0, selected: [String: JSONValue]?, truncated: Bool?
        if !fields.isEmpty {
            let (kept, bytes, cut) = try select(from: payload, of: entry)
            (selected, fieldBytes, truncated) = (kept, bytes, cut)
        }
        let row = TraceRow(id: receipt?["id"]?.stringValue, turnID: entry.event.turnId, sessionID: entry.event.sessionId,
            at: receiptView ? nil : entry.event.jsonRow.objectValue?["ts"]?.stringValue,
            line: receiptView ? try Self.line(entry, payload: payload, status: status) : "", kind: entry.event.kind, title: String(entry.title.prefix(160)),
            status: status, surface: entry.event.surface, payloadKeys: receiptView ? [] : payload.keys.sorted(),
            receipt: !receiptView && fields.isEmpty ? payload["receipt"] : nil,
            payload: selected, payloadTruncated: truncated)
        let bytes = !receiptView || reach.isCode
            ? try JSONValue.object(receiptView ? TraceReceipt(row).fields() : TraceEntry(row).fields()).serializedData(pretty: false).count : 0
        return Written(row: row, at: entry.event.ts, fieldBytes: fieldBytes, bytes: bytes)
    }

    private func select(from payload: [String: JSONValue], of entry: Entry) throws -> ([String: JSONValue], Int, Bool) {
        var selected: [String: JSONValue] = [:], selectedBytes = "{}".utf8.count, truncated = false
        for key in fields {
            guard selected[key] == nil, let value = payload[key] else { continue }
            if key == "result", entry.event.kind == "tool.dispatch",
               ["trace.recent", "recent_trace_summary", "trace.receipts", "trace_receipts"].contains(entry.receipt?["action"]?.stringValue ?? entry.title) {
                truncated = true
                continue
            }
            let redacted = TurnTraceRedactor.redactValue(.object([key: value]))
            let bytes = (selected.isEmpty ? 0 : selectedBytes) + (try redacted.serializedData(pretty: false).count)
            if bytes <= reach.bytes(8 * 1024), case .object(let safe) = redacted {
                selected[key] = safe[key]
                selectedBytes = bytes
            } else {
                truncated = true
            }
        }
        return (selected, selectedBytes, truncated)
    }

    private static func line(_ entry: Entry, payload: [String: JSONValue], status: String) throws -> String {
        let receipt = entry.receipt, result = receipt?["resultReceipt"]?.objectValue
        let came = receipt.flatMap { ActCame(in: $0) }, did = Self.did(receipt)
        let reason = (came?.to == .notDone ? nil : came?.words) ?? payload["errorDetail"]?.stringValue
            ?? receipt?["errorDetail"]?.stringValue ?? receipt?["outcomeDetail"]?.stringValue
            ?? result?["reason"]?.stringValue ?? result?["detail"]?.stringValue ?? result?["message"]?.stringValue
            ?? receipt?["reason"]?.stringValue.flatMap { $0 == "tool dispatch completed" ? nil : $0 }
        let outcome = status == "waiting" ? status : receipt?["resultClass"] == .string("preview") ? "preview"
            : came.map { $0.to == .done ? did?.rawValue ?? $0.to.rawValue : $0.to.rawValue } ?? status
        let name = (receipt?["action"]?.stringValue ?? entry.title).split(whereSeparator: \.isNewline).joined(separator: " ")
        let prefix = "\(NativeTimestampFormat.localInstant(entry.event.ts.ISO8601Format(), in: .current)) \(String(name.unicodeScalars.prefix(80))) "
        var line = prefix + outcome
        if let message = Self.message(kind: entry.event.kind, payload: payload) {
            let original = message.facts["standing"]?.stringValue ?? AgentMessageStanding.savedWord(result?["result"]?.objectValue ?? result ?? [:])
            if let original, did != .looked { line = prefix + original }
            let later = payload["receipt"]?.objectValue?["later_facts"]?.arrayValue ?? []
            if let now = later.last?.objectValue?["now"]?.stringValue {
                line += " → " + now
            } else if later.contains(where: { $0.objectValue?["fact"] == .string("read") && $0.objectValue?["state"] == .string("observed") }) {
                line += " → answer or read observed"
            } else if later.contains(where: { $0.objectValue?["fact"] == .string("reached") && $0.objectValue?["state"] == .string("observed") }) {
                line += " → recipient acknowledgment"
            }
            line += " · " + TurnTraceRedactor.redactText(message.id)
        } else if let reason, let detail = ChatToolOutcome.failureDetail(.string(reason)) { line += " — " + detail }
        let scalars = line.unicodeScalars
        let bounded = try EncodedPrefix.largestPrefix(count: scalars.count, maximumEncodedBytes: 480) { count in
            try JSONValue.string(String(scalars.prefix(count))).serializedData(pretty: false)
        }
        return String(scalars.prefix(bounded.included))
    }
}
