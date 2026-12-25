import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Acts.swift` | A completed act as the after-turn reading is given it: what it was about, what it did and came to, what it was asked and what stands in its outcome, the shortest facts whole and the longest cut with their length named; its completion number names the receipt |

extension MindMemoryJudgment {
    private static let askedLimit = 300
    private static let outcomeLimit = 2_000

    static func told(_ acts: [MemoryManagerAct]) -> (rows: [JSONValue], ids: [String: String]) {
        var ids: [String: String] = [:], names: [String: String] = [:]
        var accounts = acts.map(\.record)
        while let row = accounts.popLast() {
            guard let act = row.objectValue else { continue }
            accounts += act["steps"]?.arrayValue ?? []
            guard let id = act["id"]?.nonblankString, case .int(let order)? = act["order"] else { continue }
            let key = "a\(order)"
            names[id] = key
            ids[key] = ids[key] == nil ? id : ""
        }
        return (acts.map { told($0.record, names: names) }, ids.filter { !$0.value.isEmpty })
    }

    private static func told(_ account: JSONValue, names: [String: String]) -> JSONValue {
        guard case .object(var act) = account else { return account }
        for field in ["id", "within"] {
            if let id = act[field]?.stringValue, let name = names[id] { act[field] = .string(name) }
        }
        act["order"] = nil
        let did = ActDid(in: act), came = ActCame(in: act)
        let seen = MemoryManagerAct.witnessed(in: act)
        act[MemoryManagerAct.aboutKey] = seen.isEmpty ? nil : .array(seen)
        act[ActDid.key] = did.map { .string($0.rawValue) }
        act[ActCame.key] = came == ActCame(.done) ? nil : came?.json
        act["target"] = act["target"].map { cut($0, to: askedLimit) }
        if case .object(var outcome)? = act["outcome"] {
            if did != nil {
                outcome["read_only"] = nil
                if [.string("none"), .string("occurred")].contains(outcome["effects"]) { outcome["effects"] = nil }
            }
            act["outcome"] = outcome.isEmpty ? nil : cut(.object(outcome), to: outcomeLimit)
        }
        if case .array(let steps)? = act["steps"] { act["steps"] = .array(steps.map { told($0, names: names) }) }
        return .object(act)
    }

    private static func size(_ value: JSONValue) -> Int { (try? value.serialize(pretty: false).count) ?? 0 }

    private static func cut(_ value: JSONValue, to room: Int) -> JSONValue {
        guard size(value) > room else { return value }
        var left = room, hidden = 0
        switch value {
        case .string(let words):
            let kept = max(room - 40, 40), head = kept * 5 / 6
            guard words.count > kept else { return value }
            return .string(String(words.prefix(head)) + "\n[… \(words.count - kept) characters not shown …]\n" + String(words.suffix(kept - head)))
        case .object(let fields):
            var shown: [String: JSONValue] = [:]
            let facts = fields.map { (key: $0.key, value: $0.value, size: size($0.value)) }.sorted { ($0.size, $0.key) < ($1.size, $1.key) }
            for fact in facts {
                guard left > 80 else { hidden += 1; continue }
                let part = cut(fact.value, to: left - fact.key.count - 6)
                shown[fact.key] = part
                left -= size(part) + fact.key.count + 6
            }
            if hidden > 0 { shown["not_shown"] = .int(Int64(hidden)) }
            return .object(shown)
        case .array(let items):
            var shown: [JSONValue] = []
            for item in items {
                guard left > 80 else { hidden += 1; continue }
                let part = cut(item, to: left)
                shown.append(part)
                left -= size(part) + 2
            }
            return .array(hidden == 0 ? shown : shown + [.string("[… \(hidden) more not shown …]")])
        default: return value
        }
    }
}
