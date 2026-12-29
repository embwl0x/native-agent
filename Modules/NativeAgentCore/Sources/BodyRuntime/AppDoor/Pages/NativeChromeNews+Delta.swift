import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeChromeNews+Delta.swift` | What changed between two whole reads of a watched page, each item followed by its own element |

extension NativeChromeNews {
    struct Interest {
        let document: JSONValue
        let url: JSONValue
        let elements: Set<String>
        let parents: Set<String>
        let sections: Set<String>
        let waiting: String?
        let navigation: Bool
        let directed: Bool

        init?(_ snapshot: [String: JSONValue], input: [String: JSONValue], target: ChromePageMirror.Row?) {
            guard let document = snapshot["documentId"], document.nonemptyString != nil,
                  let url = snapshot["url"], url.nonemptyString != nil else { return nil }
            self.document = document
            self.url = url
            let reading = snapshot["reading"]?.objectValue
            navigation = input["condition"] == .string("navigation_settled") && !NativeChromeNews.arrived(snapshot)
            let query = input["condition"] == .string("text") ? input["text"] : reading?["find"]?.objectValue?["text"]
            let needle = query?.nonblankString.map(ChromePageMirror.norm)
            let nodes = (snapshot["nodes"]?.arrayValue ?? []).compactMap(\.objectValue)
            let focused = target.flatMap { row in
                nodes.contains { $0["frameDocumentId"]?.nonemptyString == row.place?.document } ? row : nil
            }
            directed = focused != nil || needle != nil
            let found = nodes.filter { node in
                if let needle, !needle.isEmpty {
                    return ["name", "text"].contains { key in
                        node[key]?.stringValue.map { ChromePageMirror.norm($0).contains(needle) } == true
                    }
                }
                if let target = focused {
                    guard let place = target.place, place.document == node["frameDocumentId"]?.nonemptyString else { return false }
                    if let identity = target.identity, identity == ChromePageText.identity(node) { return true }
                    if let form = target.place?.path, !form.isEmpty, node["form"]?.objectValue?["path"] == .string(form) { return true }
                    return false
                }
                return node["overlay"] == .bool(false) && node["readPosition"]?.objectValue?["complementary"] != .bool(true)
                    && node["overlayUnknown"] != .bool(true) && node["frameId"] == .int(0)
            }
            waiting = found.isEmpty && needle?.isEmpty == false ? needle : nil
            elements = Set(found.compactMap(ChromePageText.identity))
            sections = focused == nil && needle == nil ? [] : Set(found.compactMap { $0["sectionPath"]?.nonemptyString })
            parents = Set(found.compactMap { node -> String? in
                guard ["list", "feed", "table", "grid", "log", "form"].contains(node["role"]?.stringValue ?? "") else { return nil }
                return ChromePageText.identity(node)
            })
        }

        func matches(_ fields: [String: JSONValue]) -> Bool {
            fields["documentId"] == document && fields["url"] == url
        }
    }

    static func arrived(_ fields: [String: JSONValue]) -> Bool {
        guard let reading = fields["reading"]?.objectValue, reading["pageMoved"] == .bool(false),
              let arrival = reading["arrival"]?.objectValue, arrival["missing"] == nil,
              let by = arrival["by"], [JSONValue.null, .string("content_present"), .string("document_loaded")].contains(by),
              fields["rendering"]?.objectValue?["readyState"] == .string("complete"),
              fields["summary"]?.objectValue?["gaps"]?.arrayValue?.isEmpty == true
        else { return false }
        return true
    }

    private struct Item {
        let identity: String?
        let path: String?
        let content: [String: JSONValue]
        let parent: Int?
        var words: String { NativeChromeNews.words(content) }
    }

    private static func words(_ node: [String: JSONValue]) -> String {
        [text(node["name"]), text(node["text"]), text(node["value"])].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func delta(_ before: [String: JSONValue], _ after: [String: JSONValue], interest: Interest?) throws -> (summary: String, content: String)? {
        guard let interest, interest.matches(before), arrived(after) else { return nil }
        if interest.navigation && !arrived(before) { return navigation(before, after) }
        guard interest.matches(after), arrived(before) || interest.waiting != nil else { return nil }
        if let waiting = interest.waiting {
            func match(_ page: [String: JSONValue]) -> String? {
                for case .object(let node) in page["nodes"]?.arrayValue ?? [] where node["elementPath"]?.nonemptyString != nil {
                    let line = Self.words(node)
                    if ChromePageMirror.norm(line).contains(waiting) { return line }
                }
                return nil
            }
            guard match(before) == nil, let line = match(after) else { return nil }
            return ("Page now shows " + String(line.prefix(120)), line)
        }
        let old = items(before, interest), new = items(after, interest)
        let found = paired(old, new)
        let pairs = found.pairs
        var added = found.added, removed = found.removed
        if cut(before) {
            let last = pairs.map { $0.new }.max() ?? -1
            added.removeAll { $0 > last }
        }
        if cut(after) {
            let last = pairs.map { $0.old }.max() ?? -1
            removed.removeAll { $0 > last }
        }
        if !interest.directed {
            added.removeAll { new[$0].parent == nil }
            removed.removeAll { old[$0].parent == nil }
        }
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
        let words = added.map { new[$0].words } + edited.map { new[$0.new].words } + removed.map { old[$0].words }
        guard !details.isEmpty || (interest.directed && moved > 0) else { return nil }
        let summary = ContextSecretContentPolicy.redactedFragment(
            "Page: \(arrivals.count) added, \(departures.count) removed, \(edited.count) changed, \(moved) moved items"
            + (details.isEmpty ? "" : "; " + details.prefix(4).joined(separator: "; ")))
        return (summary, words.filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    static func textChanges(_ before: [String], _ after: [String]) -> [(added: Bool, line: Int, text: String)] {
        let difference = after.difference(from: before)
        var changes: [(Bool, Int, String)] = []
        for case .insert(let at, let text, _) in difference.insertions { changes.append((true, at + 1, text)) }
        for case .remove(let at, let text, _) in difference.removals { changes.append((false, at + 1, text)) }
        return changes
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

    private static func items(_ fields: [String: JSONValue], _ interest: Interest) -> [Item] {
        let all = (fields["nodes"]?.arrayValue ?? []).compactMap(\.objectValue)
        let parents = Set(all.compactMap { node -> String? in
            guard let identity = ChromePageText.identity(node), interest.parents.contains(identity) else { return nil }
            return node["nodeId"]?.nonemptyString
        })
        let nodes = all.filter { node in
            guard node["elementPath"]?.nonemptyString != nil else { return false }
            if let identity = ChromePageText.identity(node), interest.elements.contains(identity) { return true }
            guard node["overlay"] == .bool(false), node["overlayUnknown"] != .bool(true),
                  node["readPosition"]?.objectValue?["complementary"] != .bool(true) else { return false }
            return node["parentNodeId"]?.nonemptyString.map(parents.contains) == true
                || node["sectionPath"]?.nonemptyString.map(interest.sections.contains) == true
        }
        let places = Dictionary(nodes.enumerated().compactMap { place, node in node["nodeId"]?.nonemptyString.map { ($0, place) } },
            uniquingKeysWith: { first, _ in first })
        return nodes.map { node in
            var content = node.filter { ["role", "name", "text", "value", "url", "select"].contains($0.key) }
            if let states = node["states"]?.objectValue {
                content["states"] = .object(states.filter { !["blockedByModal", "blockingDialogs"].contains($0.key) })
            }
            return Item(identity: ChromePageText.identity(node), path: node["elementPath"]?.nonemptyString,
                content: content,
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
            for child in among where items[child].parent.map(inside.contains) ?? false {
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

    private static func cut(_ fields: [String: JSONValue]) -> Bool {
        fields["readMore"]?.objectValue != nil || fields["summary"]?.objectValue?["truncated"] != .bool(false)
    }

    private static func lines(_ fields: [String: JSONValue]) -> [String] {
        guard let raw = fields["summary"]?.objectValue?["text"]?.stringValue else { return [] }
        return ContextSecretContentPolicy.redactedFragment(raw).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
            .map { ChromePageText.safe(String($0)).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func text(_ value: JSONValue?) -> String {
        value?.stringValue.map { ChromePageText.safe(ContextSecretContentPolicy.redactedFragment($0)) } ?? ""
    }
}
