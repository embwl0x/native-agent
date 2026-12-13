import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ClockWork+ScheduledReads.swift` | Read watch deltas and scheduled scan news |

extension ClockWork {

    public static func watch(id: String, name: String, actionId: String, seen last: [String]?, output: JSONValue,
                             complete: Bool = false) async throws -> (seen: [String], fresh: Int) {
        var payload = output
        if case .object(let receipt) = payload, receipt["action"] != nil, let result = receipt["result"] { payload = result }
        if case .object(var read) = payload {
            for key in ["calls", "changed", "read_only", "irreversible", "effect", "dispatch_receipt_id", "dispatch_receipt_source"] { read[key] = nil }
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
                return .object(fields.filter { $0.key != "timeZone" }.reduce(into: [String: JSONValue]()) { $0[$1.key] = meaning($1.value, field: $1.key) })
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
        func identifier(_ key: String) -> Bool { key == "id" || key.hasSuffix("Id") || key.hasSuffix("_id") || key.hasSuffix("ID") }
        let keys = try rows.map { row in
            let ids = row.filter { identifier($0.key) }
            let changed = row.filter { key, value in
                guard key == "modified_at" || key == "modifiedAt" else { return false }
                switch value {
                case .string(let stamp): return !stamp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case .int, .double: return true
                default: return false
                }
            }
            return try "meaning:" + meaning(.object(ids.isEmpty || changed.isEmpty ? row : ids.merging(changed) { id, _ in id })).digest
        }
        let present: [String] = try complete ? rows.compactMap { row -> String? in
            var ids = row.filter { identifier($0.key) }
            guard !ids.isEmpty else { return nil }
            if row["isRecurring"] == .bool(true),
               let start = NativeTimestampFormat.parseOptionalISO8601FractionalFirst((row["startAt"] ?? row["start"])?.stringValue) {
                ids["startAt"] = .string(String(Int64(start.timeIntervalSince1970)))
            }
            let ends = NativeTimestampFormat.parseOptionalISO8601FractionalFirst((row["endAt"] ?? row["end"])?.stringValue)
            return try "id:" + meaning(.object(ids)).digest + (ends.map { "@" + String(Int64($0.timeIntervalSince1970)) } ?? "")
        } : (last ?? []).filter { $0.hasPrefix("id:") }
        func identity(_ key: String) -> Substring { key.prefix { $0 != "@" } }
        let baseline = keys + present
        guard let last, last.allSatisfy({ $0.hasPrefix("meaning:") || $0.hasPrefix("id:") }) else { return (baseline, 0) }
        var seen = Set(last)
        let fresh = rows.indices.filter { seen.insert(keys[$0]).inserted }
        let now = Date()
        var still = Set(present.map(identity))
        let gone = complete ? last.filter { key in
            guard key.hasPrefix("id:"), !still.contains(identity(key)) else { return false }
            if let at = key.firstIndex(of: "@"), let end = Double(key[key.index(after: at)...]), end <= now.timeIntervalSince1970 { return false }
            return still.insert(identity(key)).inserted
        } : []
        guard !fresh.isEmpty || !gone.isEmpty else { return (baseline, 0) }
        var summary: [String] = []
        if let firstFresh = fresh.first {
            let shared = rows[firstFresh].filter { key, value in
                !identifier(key) && fresh.count > 1 && fresh.allSatisfy { rows[$0][key] == value }
            }
            func content(_ row: [String: JSONValue]) -> String {
                row.keys.sorted().compactMap { key -> String? in
                    guard !identifier(key), let value = row[key] else { return nil }
                    let text = value.scalarText.flatMap { $0.isEmpty ? nil : $0 }
                    return "\(key): \(text ?? String(describing: value))"
                }.joined(separator: ", ")
            }
            let lines = fresh.prefix(5).map { index in
                let line = content(rows[index].filter { shared[$0.key] == nil })
                return line.isEmpty ? "distinct observation \(index + 1)" : line
            }
            let context = shared.isEmpty ? "" : "Shared context: \(content(shared))\n"
            let more = fresh.count > 5 ? "\nand \(fresh.count - 5) more; \(actionId) reads them all." : ""
            summary.append("\(fresh.count) new since the last read:\n" + context + lines.map { "• " + $0 }.joined(separator: "\n") + more)
        }
        if !gone.isEmpty {
            summary.append("\(gone.count) from the last read no longer \(gone.count == 1 ? "appears" : "appear"): removed, completed or moved "
                + "out of what \(actionId) reads.")
        }
        try Task.checkCancellation()
        let accepted = await SenseNewsBoard.shared.post(SenseNews(senseID: actionId, version: 1,
            address: "\(name) (scheduled \(id))",
            summary: summary.joined(separator: "\n"),
            at: now, observationID: id, changeID: (fresh.map { keys[$0] } + gone).joined(separator: ",")))
        guard accepted else {
            try Task.checkCancellation()
            throw NSError(domain: "NativeAgentScheduler", code: -411, userInfo: [
                NSLocalizedDescriptionKey: "watch_news_not_saved: unread news was not durably accepted; the previous observation baseline is retained."
            ])
        }
        return (baseline, fresh.count + gone.count)
    }


    public func scan(id: String, payload: [String: JSONValue], seen: [String]) async throws -> [String] {
        let surfaced = try await NativeAgentScheduledProactiveScan.evaluate(dataRoot: root, payload: payload, seen: seen)
        for opportunity in surfaced {
            try Task.checkCancellation()
            guard await SenseNewsBoard.shared.post(SenseNews(senseID: "proactive_scan", version: 1,
                address: "Proactive scan (scheduled \(id))",
                summary: "\(opportunity.title)\n\(opportunity.summary)\n\(opportunity.detail)",
                at: Date(), observationID: opportunity.id, changeID: opportunity.id)) else {
                try Task.checkCancellation()
                throw NSError(domain: "NativeAgentScheduler", code: -411, userInfo: [
                    NSLocalizedDescriptionKey: "scan_news_not_saved: a surfaced opportunity was not durably accepted."
                ])
            }
        }
        return seen + surfaced.map(\.id)
    }
}
