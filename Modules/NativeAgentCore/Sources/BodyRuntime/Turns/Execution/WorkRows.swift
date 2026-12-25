import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `WorkRows.swift` | `WorkRows`: what is new, changed, taken out or gone between two answers to the same read, row by row and field by field; how long ago is left out, except in a value the agent chose to watch, and so are the fields the read's owner says are only about the looking (`AppAction.looked`) |

enum WorkRows {
    private static let names = ["id", "handle", "uuid", "ref_id", "ref", "url", "path", "key", "name", "title", "subject", "sha"]

    static func rollingLists(in answer: JSONValue, for call: [String: JSONValue]?) -> Set<String> {
        guard call?["action"] == .string("github.read"), call?["args"]?.objectValue?["since"] == nil,
              answer.objectValue?["since"] != nil else { return [] }
        return ["talk", "commits", "runs", "threads", "releases"]
    }

    static func news(in now: JSONValue, since before: JSONValue?, primary: String?, looked: Set<String>, matching: Bool, partial: Bool, watching: Bool = false, pages: Set<String>? = nil) -> String? {
        let now = without(looked, now), before = before.map { without(looked, $0) }
        guard let before else { return "No earlier comparison. " + text(primary.flatMap { now.objectValue?[$0] } ?? now) }
        guard matching else {
            let visible = (now.objectValue ?? [:]).filter { $0.value.arrayValue != nil }.keys.sorted()
            return visible.isEmpty ? "Coverage changed" : "Coverage changed. Lists in view: " + visible.joined(separator: ", ")
        }
        guard now != before else { return nil }
        var lines: [String] = []
        var current = now, previous = before
        if let fields = now.objectValue, let old = before.objectValue {
            let lists = Set(fields.keys).union(old.keys).filter {
                $0 != primary && (fields[$0]?.arrayValue != nil || old[$0]?.arrayValue != nil)
            }
            for key in lists.sorted() where !same(fields[key], old[key]) {
                guard let rows = fields[key]?.arrayValue, let prior = old[key]?.arrayValue else {
                    lines.append(key + " coverage changed")
                    continue
                }
                let delta = changes(rows, since: prior, partial: pages?.contains(key) ?? partial, watching: watching)
                if primary == nil, !delta.isEmpty {
                    lines.append(key + "\n" + delta.map(\.line).joined(separator: "\n"))
                    continue
                }
                let ids = delta.compactMap { $0.id }.prefix(8).joined(separator: ", ")
                let shown = ids.count > 128 ? String(ids.prefix(127)) + "…" : ids
                lines.append(key + (shown.isEmpty ? " changed" : " changed: " + shown))
            }
            if let primary, let a = fields[primary], let b = old[primary] {
                (current, previous) = (a, b)
            } else {
                current = .object(fields.filter { !lists.contains($0.key) })
                previous = .object(old.filter { !lists.contains($0.key) })
            }
        }
        if watching ? !alike(current, previous) : !same(current, previous) {
            if let after = read(current), let earlier = read(previous) {
                let delta = changes(after, since: earlier, partial: partial, watching: watching)
                if delta.isEmpty, current.arrayValue != nil { lines.append("Order changed") }
                lines += delta.map(\.line)
            } else { lines.append(text(current)) }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func without(_ looked: Set<String>, _ value: JSONValue) -> JSONValue {
        guard !looked.isEmpty else { return value }
        return switch value {
        case .object(let fields): .object(fields.filter { !looked.contains($0.key) }.mapValues { without(looked, $0) })
        case .array(let rows): .array(rows.map { without(looked, $0) })
        default: value
        }
    }

    private static func changes(_ after: [JSONValue], since earlier: [JSONValue], partial: Bool, watching: Bool) -> [(id: String?, line: String)] {
        var exact = Dictionary(grouping: earlier.indices, by: { earlier[$0] })
        var matched = Set<Int>()
        let open = after.filter { row in
            guard let index = exact[row]?.popLast() else { return true }
            matched.insert(index)
            return false
        }
        var named: [String: [Int]] = [:]
        for index in earlier.indices.reversed() where !matched.contains(index) {
            let row = earlier[index]
            if row.objectValue != nil, let name = name(row) { named[name, default: []].append(index) }
        }
        var fresh: [JSONValue] = []
        var moved: [(name: String, now: [String: JSONValue], fields: Set<String>)] = []
        for row in open {
            guard let name = name(row), let fields = row.objectValue,
                  let at = named[name]?.popLast(), let was = earlier[at].objectValue else { fresh.append(row); continue }
            matched.insert(at)
            moved.append((name, fields, Set(fields.keys).union(was.keys).filter { !same(fields[$0], was[$0]) }))
        }
        let left = earlier.indices.filter { !matched.contains($0) }.map { earlier[$0] }
        var literals = Set<String>()
        if fresh.contains(where: { $0.stringValue != nil }) || left.contains(where: { $0.stringValue != nil }) {
            for row in fresh + left where row.stringValue == nil { literals.insert(text(row)) }
        }
        func label(_ row: JSONValue) -> String? {
            guard let string = row.stringValue, literals.contains(string) else { return name(row) }
            var quoted = ""
            JSONValue.encodeString(string, into: &quoted)
            return quoted
        }
        var lines = fresh.map { row in
            let id = label(row)
            let words = row.stringValue == nil ? text(row) : (id ?? text(row))
            return (id, (partial ? "  now shown: " : "  new: ") + words)
        }
        for row in moved {
            let fields = row.fields
            guard !fields.isEmpty else { continue }
            let now = row.now.filter { fields.contains($0.key) }, out = fields.filter { row.now[$0] == nil }.sorted()
            var parts: [String] = []
            if !now.isEmpty { parts.append("now: \(text(.object(now)))") }
            if !out.isEmpty { parts.append((partial ? "not shown: " : "no longer has: ") + out.joined(separator: ", ")) }
            lines.append((row.name, "  \(row.name) \(parts.joined(separator: "; "))"))
        }
        for row in left.prefix(watching ? left.count : 12) {
            let id = label(row)
            lines.append((id, (partial ? "  outside this page: " : "  gone: ") + (id ?? String(text(row).prefix(120)))))
        }
        if !watching, left.count > 12 { lines.append((nil, "and \(left.count - 12) more")) }
        return lines
    }

    private static func read(_ value: JSONValue) -> [JSONValue]? {
        if let rows = value.arrayValue { return rows }
        guard let fields = value.objectValue else { return nil }
        return fields.sorted { $0.key < $1.key }.map { .object(["name": .string($0.key), "value": $0.value]) }
    }

    private static func same(_ a: JSONValue?, _ b: JSONValue?) -> Bool {
        switch (a, b) {
        case let (.array(rows)?, .array(old)?):
            rows.elementsEqual(old) { same($0, $1) }
        case let (.object(fields)?, .object(old)?):
            fields.count == old.count && fields.allSatisfy { same($0.value, old[$0.key]) }
        default:
            a == b || isAge(a) && isAge(b)
        }
    }

    private static func alike(_ a: JSONValue, _ b: JSONValue) -> Bool {
        guard let chosen = a.objectValue, let old = b.objectValue, chosen.count == old.count else { return a == b }
        return chosen.allSatisfy { key, value in value.scalarText == nil ? same(value, old[key]) : value == old[key] }
    }

    private static func isAge(_ value: JSONValue?) -> Bool {
        guard let text = value?.stringValue, text.count <= 64 else { return false }
        return text.lowercased().range(of: #"^(just now|now|yesterday|((about|over|almost) )?\d+ ?[a-z]+( \d+ ?[a-z]+)* (ago|old))$"#,
                                       options: .regularExpression) != nil
    }

    private static func name(_ row: JSONValue) -> String? {
        guard let fields = row.objectValue else { return row.stringValue }
        return names.lazy.compactMap { fields[$0]?.scalarText?.trimmedNonEmpty }.first
    }

    private static func text(_ value: JSONValue) -> String {
        value.stringValue ?? (try? value.serialize(pretty: false)) ?? ""
    }
}
