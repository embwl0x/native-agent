import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeChromeNews+Delta.swift` | What changed between two whole reads of a watched page, each item followed by its own element |

extension NativeChromeNews {
    private struct Item {
        let identity: String?
        let path: String?
        let content: [String: JSONValue]
        let parent: Int?
        var words: String {
            [NativeChromeNews.text(content["name"]), NativeChromeNews.text(content["text"]), NativeChromeNews.text(content["value"])]
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    static func delta(_ before: [String: JSONValue], _ after: [String: JSONValue]) throws -> (summary: String, content: String)? {
        if before["url"] != after["url"] || newDocument(before, after) { return navigation(before, after) }
        let old = items(before), new = items(after)
        let found = paired(old, new)
        let pairs = found.pairs
        var added = found.added, removed = found.removed
        if let last = pairs.map({ $0.new }).max(), cut(before) { added.removeAll { $0 > last } }
        if let last = pairs.map({ $0.old }).max(), cut(after) { removed.removeAll { $0 > last } }
        let edited = pairs.filter { old[$0.old].content != new[$0.new].content }
        let order = pairs.map { $0.old }
        let moved = order.difference(from: order.sorted()).insertions.count
        let arrivals = topmost(added, in: new), departures = topmost(removed, in: old)

        var details: [String] = []
        for index in arrivals.prefix(3) { details.append("added " + label(index, in: new, among: added)) }
        for index in departures.prefix(max(0, 3 - details.count)) { details.append("removed " + label(index, in: old, among: removed)) }
        for pair in edited.prefix(max(0, 3 - details.count)) {
            let states = try stateChanges(old[pair.old].content, new[pair.new].content)
            details.append("changed " + label(pair.old, in: old, among: []) + " → " + label(pair.new, in: new, among: []) + states)
        }
        var words = added.map { new[$0].words } + edited.map { new[$0.new].words } + removed.map { old[$0].words }
        if added.isEmpty, removed.isEmpty, edited.isEmpty, !cut(before), !cut(after) {
            let difference = lines(after).difference(from: lines(before))
            for case .insert(_, let line, _) in difference.insertions { details.append("added text: " + String(line.prefix(120))); words.append(line) }
            for case .remove(_, let line, _) in difference.removals { details.append("removed text: " + String(line.prefix(120))); words.append(line) }
        }
        if before["title"] != after["title"] { details.append("title: \(text(before["title"])) → \(text(after["title"]))") }
        let gapsBefore = before["summary"]?.objectValue?["gaps"], gapsAfter = after["summary"]?.objectValue?["gaps"]
        let coverage = gapsBefore == gapsAfter ? ""
            : "; coverage: \(gapsBefore?.arrayValue?.count ?? 0) → \(gapsAfter?.arrayValue?.count ?? 0) unreadable parts"
        guard !details.isEmpty || moved > 0 || !coverage.isEmpty else { return nil }
        let summary = ContextSecretContentPolicy.redactedFragment(
            "Page: \(arrivals.count) added, \(departures.count) removed, \(edited.count) changed, \(moved) moved items"
            + coverage + (details.isEmpty ? "" : "; " + details.prefix(4).joined(separator: "; ")))
        return (summary, words.filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private static func navigation(_ before: [String: JSONValue], _ after: [String: JSONValue]) -> (summary: String, content: String) {
        func endpoint(_ value: JSONValue?) -> String {
            let url = text(value)
            return String(url.prefix(300)) + (url.count > 300 ? "…" : "")
        }
        let sections = (after["reading"]?.objectValue?["sections"]?.arrayValue ?? []).compactMap { value -> String? in
            let name = text(value)
            return name.isEmpty ? nil : String(name.prefix(32))
        }.prefix(3)
        let summary = ContextSecretContentPolicy.redactedFragment("Navigation: now \(String(text(after["title"]).prefix(60)))"
            + (sections.isEmpty ? "" : "; top sections: " + sections.joined(separator: ", "))
            + (before["url"] == nil ? "; \(endpoint(after["url"]))" : "; \(endpoint(before["url"])) → \(endpoint(after["url"]))"))
        return (summary, ([text(after["title"])] + lines(after)).filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private static func paired(_ old: [Item], _ new: [Item]) -> (pairs: [(old: Int, new: Int)], added: [Int], removed: [Int]) {
        var pairs: [(old: Int, new: Int)] = []
        var left = Array(old.indices), right = Array(new.indices)
        func match<Key: Hashable>(_ key: (Item) -> Key?) {
            var waiting: [Key: [Int]] = [:]
            for index in left.reversed() { if let key = key(old[index]) { waiting[key, default: []].append(index) } }
            var taken: Set<Int> = []
            right.removeAll { index in
                guard let key = key(new[index]), let held = waiting[key]?.popLast() else { return false }
                pairs.append((held, index)); taken.insert(held)
                return true
            }
            left.removeAll { taken.contains($0) }
        }
        match { item in item.identity }
        match { item in JSONValue.object(item.content) }
        match { item in item.identity == nil ? item.path : nil }
        return (pairs.sorted { $0.new < $1.new }, right, left)
    }

    private static func items(_ fields: [String: JSONValue]) -> [Item] {
        let nodes = (fields["nodes"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["elementPath"]?.nonemptyString != nil }
        let places = Dictionary(nodes.enumerated().compactMap { place, node in node["nodeId"]?.nonemptyString.map { ($0, place) } },
            uniquingKeysWith: { first, _ in first })
        return nodes.map { node in
            Item(identity: ChromePageText.identity(node), path: node["elementPath"]?.nonemptyString,
                content: node.filter { ["role", "name", "text", "value", "url", "actions", "states", "select"].contains($0.key) },
                parent: node["parentNodeId"]?.nonemptyString.flatMap { places[$0] })
        }
    }

    private static func topmost(_ indices: [Int], in items: [Item]) -> [Int] {
        let held = Set(indices)
        return indices.filter { index in items[index].parent.map { !held.contains($0) } ?? true }
    }

    private static func label(_ index: Int, in items: [Item], among: [Int]) -> String {
        var words = items[index].words
        if words.isEmpty {
            var inside: Set<Int> = [index]
            for child in among where items[child].parent.map { inside.contains($0) } ?? false {
                inside.insert(child)
                words += (words.isEmpty ? "" : " ") + items[child].words
            }
        }
        return String((text(items[index].content["role"]) + " “" + words + "”").prefix(120))
    }

    private static func stateChanges(_ old: [String: JSONValue], _ new: [String: JSONValue]) throws -> String {
        let before = old["states"]?.objectValue ?? [:], after = new["states"]?.objectValue ?? [:]
        func value(_ raw: JSONValue?) throws -> String {
            guard let raw else { return "absent" }
            return try raw.mapStrings(ContextSecretContentPolicy.redactedFragment).serialize(pretty: false)
        }
        let changes = try Set(before.keys).union(after.keys).sorted().filter { before[$0] != after[$0] }.map {
            try ContextSecretContentPolicy.redactedFragment($0) + ": " + value(before[$0]) + " → " + value(after[$0])
        }
        return changes.isEmpty ? "" : "; states: " + changes.joined(separator: ", ")
    }

    private static func cut(_ fields: [String: JSONValue]) -> Bool { fields["readMore"].map { $0 != .null } ?? false }

    private static func lines(_ fields: [String: JSONValue]) -> [String] {
        guard let raw = fields["summary"]?.objectValue?["text"]?.stringValue else { return [] }
        return ContextSecretContentPolicy.redactedFragment(raw).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
            .map { ChromePageText.safe(String($0)).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func text(_ value: JSONValue?) -> String {
        value?.stringValue.map { ChromePageText.safe(ContextSecretContentPolicy.redactedFragment($0)) } ?? ""
    }
}
