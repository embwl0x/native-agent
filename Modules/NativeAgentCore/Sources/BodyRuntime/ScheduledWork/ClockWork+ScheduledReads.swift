import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `ClockWork+ScheduledReads.swift` | Read watch deltas, without what a granted sense already heard, every changed row in the content it is heard by, and scheduled scan news |

extension ClockWork {
    private static let movesByItself: Set<String> = ["now", "range_start", "range_end", "modified_at", "next_window_entry"]

    public static func watch(id: String, name: String, actionId: String, seen last: [String]?, output: JSONValue,
                             complete: Bool, dataRoot: URL) async throws -> (seen: [String], fresh: Int) {
        var payload = output
        if case .object(let receipt) = payload, receipt["action"] != nil, let result = receipt["result"] { payload = result }
        if case .object(var read) = payload {
            for key in ["calls", "changed", ActDid.key, ActCame.key, "read_only", "irreversible", "effect", "dispatch_receipt_id", "dispatch_receipt_source",
                        WhoseWords.key, WhoseWords.sightKey] { read[key] = nil }
            if case .string? = read["execution"] { read["execution"] = nil }
            if let returned = read["returned"] {
                read["returned"] = nil
                let collections = read.filter { if case .array = $0.value { return true }; return false }
                switch returned {
                case .int, .double: payload = collections.isEmpty ? returned : .object(collections)
                default: payload = returned
                }
            } else {
                if read["ok"] != nil || Set(read.keys) == ["status"] {
                    read["ok"] = nil; read["status"] = nil
                }
                payload = .object(read)
            }
        }
        func project(_ value: JSONValue, collectionRoot: Bool = true) throws -> [[String: JSONValue]] {
            switch value {
            case .null:
                throw NSError(domain: "NativeAgentScheduler", code: -412, userInfo: [
                    NSLocalizedDescriptionKey: "watch_shape_unsupported: the read returned no observable content; the previous baseline is retained."
                ])
            case .array(let values):
                return try values.flatMap { try project($0, collectionRoot: false) }
            case .object(let fields):
                guard !fields.isEmpty else { return try project(.null) }
                let arrays = fields.keys.sorted().compactMap { key -> [JSONValue]? in
                    if case .array(let values)? = fields[key] { return values }; return nil
                }
                if collectionRoot, !arrays.isEmpty {
                    let siblings = fields.filter { if case .array = $0.value { return false }; return true }
                    let rows = try arrays.flatMap { try $0.flatMap { try project($0, collectionRoot: false) } }
                    return (siblings.isEmpty ? [] : [siblings]) + rows
                }
                return [fields]
            default: return [["value": value]]
            }
        }
        func meaning(_ value: JSONValue, field: String? = nil) -> JSONValue {
            switch value {
            case .object(let fields):
                return .object(fields.reduce(into: [String: JSONValue]()) { $0[$1.key] = meaning($1.value, field: $1.key) })
            case .array(let values):
                return .array(values.map { meaning($0, field: field) })
            case .string(let text) where field.map(LocalPIMConnectorActions.isoFields.contains) == true
                && text.range(of: #"T.*(Z|[+-][0-9]{2}:?[0-9]{2})$"#, options: .regularExpression) != nil:
                return NativeTimestampFormat.parseISO8601FractionalFirst(text).map { .double($0.timeIntervalSince1970) } ?? value
            default:
                return value
            }
        }
        let rows = try project(payload)
        func identifier(_ key: String) -> Bool { key == "id" || key.hasSuffix("_id") }
        func occurrence(_ row: [String: JSONValue]) -> [String: JSONValue] {
            var ids = row.filter { identifier($0.key) }
            if !ids.isEmpty, row["recurring"] == .bool(true),
               let start = NativeTimestampFormat.parseOptionalISO8601FractionalFirst((row["start_at"] ?? row["start"])?.stringValue) {
                ids["start_at"] = .string(String(Int64(start.timeIntervalSince1970)))
            }
            return ids
        }
        var keys: [String] = []
        var present: [String] = complete ? [] : (last ?? []).filter { $0.hasPrefix("id:") }
        for row in rows {
            let ids = occurrence(row)
            var changed = row
            if !ids.isEmpty, let modified = row["modified_at"] {
                switch modified {
                case .string where modified.nonblankString != nil, .int, .double:
                    changed = ids
                    changed["modified_at"] = modified
                default: break
                }
            }
            keys.append(try "row:" + meaning(.object(changed)).digest)
            if complete, !ids.isEmpty {
                let ends = NativeTimestampFormat.parseOptionalISO8601FractionalFirst((row["end_at"] ?? row["end"])?.stringValue)
                present.append(try "id:" + meaning(.object(ids)).digest + (ends.map { "@" + String(Int64($0.timeIntervalSince1970)) } ?? ""))
            }
        }
        func identity(_ key: String) -> Substring { key.prefix { $0 != "@" } }
        let baseline = keys + present
        let compare = last.map { previous in
            previous != baseline && previous.allSatisfy { $0.hasPrefix("row:") || $0.hasPrefix("id:") }
        } ?? false
        let heard = await GrantedSenses.shared.heard(by: id, reading: actionId, comparing: compare, dataRoot: dataRoot)
        guard compare, let last else { return (baseline, 0) }
        var seen = Set(last)
        let fresh = rows.indices.filter { seen.insert(keys[$0]).inserted && !heard.covers(rows[$0]) }
        let now = Date()
        var still = Set(present.map(identity))
        let gone = complete && heard.names.isEmpty ? last.filter { key in
            guard key.hasPrefix("id:"), !still.contains(identity(key)) else { return false }
            if let at = key.firstIndex(of: "@"), let end = Double(key[key.index(after: at)...]), end <= now.timeIntervalSince1970 { return false }
            return still.insert(identity(key)).inserted
        } : []
        guard !fresh.isEmpty || !gone.isEmpty else { return (baseline, 0) }
        var summary: [String] = [], content: String?
        if let firstFresh = fresh.first {
            let shared = rows[firstFresh].filter { key, value in
                !identifier(key) && fresh.count > 1 && fresh.allSatisfy { rows[$0][key] == value }
            }
            func shown(_ row: [String: JSONValue]) -> String {
                row.keys.sorted().compactMap { key -> String? in
                    guard !identifier(key), let value = row[key] else { return nil }
                    let text = value.scalarText.flatMap { $0.isEmpty ? nil : $0 }
                    return "\(key): \(text ?? String(describing: value))"
                }.joined(separator: ", ")
            }
            let lines = fresh.prefix(5).map { index in
                let line = shown(rows[index].filter { shared[$0.key] == nil })
                return line.isEmpty ? "distinct observation \(index + 1)" : line
            }
            let context = shared.isEmpty ? "" : "Shared context: \(shown(shared))\n"
            let more = fresh.count > 5 ? "\nand \(fresh.count - 5) more; \(actionId) reads them all." : ""
            summary.append("\(fresh.count) new since the last read:\n" + context + lines.map { "• " + $0 }.joined(separator: "\n") + more)
            func said(_ value: JSONValue, field: String) -> [String] {
                switch value {
                case .object(let fields): return fields.keys.sorted().flatMap { key in fields[key].map { said($0, field: key) } ?? [] }
                case .array(let values): return values.flatMap { said($0, field: field) }
                case .bool(let state): return [field + ": " + String(state)]
                case .string, .int, .double:
                    guard !identifier(field), !Self.movesByItself.contains(field) else { return [] }
                    let text = (value.scalarText ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    guard !text.isEmpty else { return [] }
                    return [LocalPIMConnectorActions.isoFields.contains(field) ? field + ": " + text : text]
                case .null: return []
                }
            }
            content = Self.heard([said(.object(shared), field: "")] + fresh.map { said(.object(rows[$0].filter { shared[$0.key] == nil }), field: "") })
        }
        if !gone.isEmpty {
            summary.append("\(gone.count) from the last read no longer \(gone.count == 1 ? "appears" : "appear"): removed, completed or moved "
                + "out of what \(actionId) reads.")
        }
        try Task.checkCancellation()
        let declared = output.objectValue?["action"] == nil ? AppActionBinding.declaredBinding(actionId)?.whose ?? .undeclared : .own
        let whose = WhoseWords.recorded(in: output) ?? declared.label(input: [:], answer: output).map { [$0] } ?? []
        let accepted = await SenseNewsBoard.shared.post(SenseNews(senseID: actionId, version: 1,
            address: "\(name) (scheduled \(id))",
            summary: summary.joined(separator: "\n"),
            at: now, observationID: id, changeID: (fresh.map { keys[$0] } + gone).joined(separator: ","), whose: whose), content: content)
        guard accepted else {
            try Task.checkCancellation()
            throw NSError(domain: "NativeAgentScheduler", code: -411, userInfo: [
                NSLocalizedDescriptionKey: "watch_news_not_saved: unread news was not durably accepted; the previous observation baseline is retained."
            ])
        }
        return (baseline, fresh.count + gone.count)
    }

    private static func heard(_ rows: [[String]]) -> String? {
        let lengths = rows.joined().map { $0.utf8.count + 2 }.sorted()
        var room = SenseNewsBoard.maximumSummaryBytes, left = lengths.count, longest = Int.max
        for length in lengths {
            let share = room / left
            guard length <= share else { longest = max(24, share - 2); break }
            room -= length
            left -= 1
        }
        let lines = rows.filter { !$0.isEmpty }.map { values in
            values.map { SenseNewsBoard.bounded($0, bytes: longest) }.joined(separator: ", ") + "."
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    public func scan(id: String, payload: [String: JSONValue], seen: [String]) async throws -> [String] {
        let scan = try await NativeAgentScheduledProactiveScan.evaluate(dataRoot: root, payload: payload, seen: seen)
        for opportunity in scan.surfaced {
            try Task.checkCancellation()
            guard await SenseNewsBoard.shared.post(SenseNews(senseID: "proactive_scan", version: 1,
                address: "Proactive scan (scheduled \(id))",
                summary: [opportunity.title, opportunity.summary, opportunity.detail].filter { !$0.isEmpty }.joined(separator: "\n"),
                at: Date(), observationID: opportunity.id, changeID: opportunity.id,
                peers: opportunity.peers, elevated: opportunity.elevated, whose: []), content: opportunity.title) else {
                try Task.checkCancellation()
                throw NSError(domain: "NativeAgentScheduler", code: -411, userInfo: [
                    NSLocalizedDescriptionKey: "scan_news_not_saved: a surfaced opportunity was not durably accepted."
                ])
            }
        }
        return scan.seen + scan.surfaced.map(\.id)
    }
}
