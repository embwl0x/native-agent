import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ClockWork+ScheduledReads.swift` | Read watch deltas and scheduled scan news |

extension ClockWork {

    /// One read of a watch. Rows are keyed by their ids and change stamp (or their whole content); the first read only sets the baseline, and later
    /// reads post the rows new or changed since the last one as news. Returns every key this read saw, for the watch to keep, and how many were new.
    /// A read whose content cannot be observed, or news the board did not accept, throws and keeps the last baseline.
    public static func watch(id: String, name: String, actionId: String, seen last: [String]?, output: JSONValue) async throws -> (seen: [String], fresh: Int) {
        var payload = output
        if case .object(let receipt) = payload, receipt["action"] != nil, let result = receipt["result"] { payload = result }
        if case .object(var read) = payload {
            // The door's receipt cannot turn an absent observation into content.
            for key in ["calls", "changed", "read_only", "irreversible", "effect", "dispatch_receipt_id", "dispatch_receipt_source"] { read[key] = nil }
            if case .string? = read["execution"] { read["execution"] = nil }
            if let returned = read["returned"] {
                // Some parts return a count and expose their content beside it.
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
                // Receipt status is not observed content. Nested detail (including a screen's controls) stays in the observation, not an empty row.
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
        let rows = try project(payload)
        func identifier(_ key: String) -> Bool { key == "id" || key.hasSuffix("Id") || key.hasSuffix("_id") || key.hasSuffix("ID") }
        // A row with ids is known by them and by when it was last changed, if it says: an edited row is news, as a new one is.
        let keys = try rows.map { row in
            let ids = row.filter { identifier($0.key) }
            let changed = row.filter { ["modified_at", "modifiedAt"].contains($0.key) }
            return try JSONValue.object(ids.isEmpty ? row : ids.merging(changed) { id, _ in id }).digest
        }
        guard let last else { return (keys, 0) }
        var seen = Set(last)
        let fresh = rows.indices.filter { seen.insert(keys[$0]).inserted }
        guard let firstFresh = fresh.first else { return (keys, 0) }
        // Agreement among rows does not make their meaningful content irrelevant.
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
        let accepted = await SenseNewsBoard.shared.post(SenseNews(senseID: actionId, version: 1,
            address: "\(name) (scheduled \(id))",
            summary: "\(fresh.count) new since the last read:\n" + context + lines.map { "• " + $0 }.joined(separator: "\n") + more,
            at: Date(), observationID: id, changeID: fresh.map { keys[$0] }.joined(separator: ",")))
        guard accepted else {
            try Task.checkCancellation()
            throw NSError(domain: "NativeAgentScheduler", code: -411, userInfo: [
                NSLocalizedDescriptionKey: "watch_news_not_saved: unread news was not durably accepted; the previous observation baseline is retained."
            ])
        }
        return (keys, fresh.count)
    }


    public func scan(id: String, payload: [String: JSONValue], seen: [String]) async throws -> [String] {
        let surfaced = try await NativeAgentScheduledProactiveScan.evaluate(dataRoot: root, payload: payload, seen: seen)
        for opportunity in surfaced {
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
