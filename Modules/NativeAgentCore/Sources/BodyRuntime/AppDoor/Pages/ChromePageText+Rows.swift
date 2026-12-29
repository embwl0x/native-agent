import Foundation
import PersistenceCore
// Blueprint: | `ChromePageText+Rows.swift` | Visible Chrome rows, link references, heading controls and table cells |

extension ChromePageText {
    struct Line {
        var number: String; var id: String; var role: String; var label: String
        var state: [String]; var acts: Bool; var references: Set<String>
        var original: String; var heading: Bool; var level: Int; var section: Int
        var rowPath: String?; var cellPath: String?
        var repeatedBlock: String? = nil
    }

    static func lines(_ visible: [Line]) -> [String] {
        var first: [String: String] = [:]
        return visible.map { original in
            var line = original
            let block = line.repeatedBlock ?? line.original
            if !block.isEmpty {
                if let number = first[block] {
                    line.label = "Same text as row " + number + "."
                    if !line.references.isEmpty {
                        line.label += " Links: " + line.references.sorted().map { "[link](\($0))" }.joined(separator: " · ")
                    }
                    if line.role == "code" { line.role = "text" }
                } else { first[block] = line.number }
            }
            if line.role == "code" {
                let fence = codeFence(line.label)
                return line.number + "  code\n" + fence + "\n" + line.label
                    + (line.label.hasSuffix("\n") ? "" : "\n") + fence
                    + (line.state.isEmpty ? "" : "  [" + line.state.joined(separator: "; ") + "]")
            }
            return String(repeating: " ", count: max(0, 3 - line.number.count)) + line.number + "  "
                + (line.role == "text" ? "" : line.role + " ") + line.label
                + (line.state.isEmpty ? "" : "  [" + line.state.joined(separator: "; ") + "]")
        }
    }

    static func renderedRows(_ nodes: [JSONValue], sourceOnly: Bool) -> [Line] {
        let index = RowIndex(nodes)
        let rows = distinctRows(nodes, index, sourceOnly: sourceOnly)
        let grouped = linkedRows(rows, index)
        if sourceOnly { return grouped }
        let headings = headingControls(grouped, index)
        let links = adjacentLinks(headings, index)
        return joinedProse(tableRows(links, byID: index.byID))
    }

    private struct RowIndex {
        var pathIDs: [String: String] = [:]
        var byID: [String: [String: JSONValue]] = [:]
        var parents: [String: String] = [:]
        var linkChildren: [String: [String]] = [:]
        var linkPaths = Set<String>()
        var headingNames = Set<String>()
        var headingChild: [String: String] = [:]

        init(_ nodes: [JSONValue]) {
            for case .object(let node) in nodes {
                guard let id = node["nodeId"]?.stringValue else { continue }
                byID[id] = node
                let heading = node["role"]?.stringValue == "heading"
                if let path = node["elementPath"]?.stringValue {
                    pathIDs[path] = id
                    if node["role"] == .string("link") { linkPaths.insert(path) }
                }
                if let parent = node["parentNodeId"]?.stringValue { parents[id] = parent }
                if let path = node["contentLinkPath"]?.stringValue, node["inline"] != .bool(true) || heading,
                   !ChromePageText.safe(node["text"]?.stringValue ?? "").isEmpty { linkChildren[path, default: []].append(id) }
                if heading {
                    let name = ChromePageText.safe(node["name"]?.stringValue ?? node["text"]?.stringValue ?? "")
                    guard !name.isEmpty else { continue }
                    headingNames.insert(name)
                    if let parent = parents[id] { headingChild[parent] = name }
                }
            }
        }
    }

    private static func linkedRows(_ rows: [Line], _ index: RowIndex) -> [Line] {
        var items = rows, folded = Set<String>()
        let positions = Dictionary(rows.indices.map { (rows[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        for link in rows where link.role == "link" {
            guard let node = index.byID[link.id], node["childTextName"] == .bool(true),
                  let path = node["elementPath"]?.stringValue, let children = index.linkChildren[path] else { continue }
            let childIDs = Set(children)
            let blocks = children.filter { child in
                var parent = index.parents[child]
                while let key = parent, key != link.id {
                    if childIDs.contains(key) { return false }
                    parent = index.parents[key]
                }
                return true
            }
            let visible = blocks.compactMap { positions[$0] }
            guard visible.count == blocks.count, let target = visible.first(where: { items[$0].heading }) ?? visible.first,
                  safe(visible.map { items[$0].original }.joined(separator: " ")) == link.original else { continue }
            items[target].label = "[\(items[target].label)](\(link.number))"
            items[target].references.insert(link.number)
            for flag in link.state where !items[target].state.contains(flag) { items[target].state.append(flag) }
            folded.insert(link.id)
        }
        return items.filter { !folded.contains($0.id) }
    }

    private static func distinctRows(_ nodes: [JSONValue], _ index: RowIndex, sourceOnly: Bool) -> [Line] {
        let byID = index.byID, pathIDs = index.pathIDs, parents = index.parents
        var labels: [String: String] = [:], items: [Line] = []
        var section = 0
        for case .object(let node) in nodes {
            guard let id = node["nodeId"]?.stringValue else { continue }
            let (role, original) = roleAndLabel(node)
            let heading = node["role"]?.stringValue == "heading"
            if heading { section += 1 }
            let acts = !Set(JSONValue.stringArray(node["actions"])).isDisjoint(with: ["click", "fill", "type", "select", "set_checked", "keypress"])
            if role == "landmark", !acts, index.headingNames.contains(safe(node["name"]?.stringValue ?? "")) {
                let whole = safe(node["text"]?.stringValue ?? "")
                if whole.isEmpty || whole == safe(node["name"]?.stringValue ?? "") { continue }
            }
            if !role.hasPrefix("h"), !acts, let heading = index.headingChild[id],
               case .array(let parts)? = node["inlineText"], !parts.isEmpty {
                let prose = parts.compactMap { value -> String? in
                    guard case .object(let part) = value, !index.linkPaths.contains(part["elementPath"]?.stringValue ?? "") else { return nil }
                    return part["text"]?.stringValue
                }.joined()
                let bare = safe(prose).trimmingCharacters(in: CharacterSet(charactersIn: " []()|·"))
                if bare == heading { continue }
            }
            var label = original
            var references = Set<String>()
            if node["preformatted"] != .bool(true), case .array(let parts)? = node["inlineText"], !parts.isEmpty {
                let plain = parts.compactMap { value -> String? in
                    guard case .object(let part) = value else { return nil }; return part["text"]?.stringValue
                }.joined()
                if safe(plain) == safe(node["text"]?.stringValue ?? "") {
                    let marked = inlineRendering(parts, pathIDs: pathIDs, ownID: id)
                    label = parts.contains { if case .object(let p) = $0 { return p["code"] == .bool(true) }; return false }
                        ? marked.label : safe(marked.label)
                    references = marked.references
                }
            }
            let state = rowState(node)
            if !acts, state.isEmpty, references.isEmpty, !original.isEmpty, !heading, role != "code",
               let ownerPath = node["textOwnerPath"]?.stringValue, let owner = pathIDs[ownerPath],
               let shown = labels[owner], safe(shown).contains(original),
               safe(byID[owner]?["text"]?.stringValue ?? "").contains(original) { continue }
            if label.isEmpty, state.isEmpty, !acts, node["kind"]?.stringValue != "cell" { continue }
            if node["inline"] == .bool(true), !heading, !acts, state.isEmpty, references.isEmpty,
               let parent = node["parentNodeId"]?.stringValue, let parentLabel = labels[parent], parentLabel.contains(original) {
                if !sourceOnly, node["tableCellPath"] != nil { labels[id] = original }
                continue
            }
            labels[id] = label
            items.append(.init(number: id.hasPrefix("n") ? String(id.dropFirst()) : id, id: id, role: role, label: label, state: state, acts: acts,
                references: references,
                original: original, heading: heading, level: Int(node["level"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 1), section: section,
                rowPath: node["tableRowPath"]?.stringValue, cellPath: node["tableCellPath"]?.stringValue))
        }
        var represented = Set(items.flatMap { $0.references.subtracting([$0.number]) })
        for item in items {
            guard case .array(let parts)? = byID[item.id]?["inlineText"], item.role != "code" else { continue }
            for case .object(let part) in parts where isFootnote(part["text"]?.stringValue ?? "") {
                if let path = part["elementPath"]?.stringValue, let target = pathIDs[path] {
                    represented.insert(target.hasPrefix("n") ? String(target.dropFirst()) : target)
                }
            }
        }
        items.removeAll { $0.role == "link" && represented.contains($0.number) }
        var kept: [Line] = []
        for item in items {
            if sourceOnly, (byID[item.id]?["textOffset"]?.strictInt ?? 0) > 0 { kept.append(item); continue }
            if item.acts || !item.state.isEmpty { kept.append(item); continue }
            guard item.role == "code" || item.cellPath != nil || item.label.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            var parent = parents[item.id], depth = 0, repeated = false
            while !repeated, let id = parent, depth < 4 {
                repeated = labels[id] == item.original
                parent = parents[id]; depth += 1
            }
            if repeated && item.references.isEmpty && !item.heading && item.cellPath == nil && item.role != "code" { continue }
            kept.append(item)
        }
        return kept
    }

    private static func headingControls(_ rows: [Line], _ index: RowIndex) -> [Line] {
        let byID = index.byID, pathIDs = index.pathIDs
        var kept = rows.enumerated().filter { index, item in
            guard item.heading, !item.acts, item.references.isEmpty else { return true }
            return rows.dropFirst(index + 1).prefix { !$0.heading || $0.level > item.level }.contains {
                (!$0.heading || !$0.references.isEmpty) && !$0.label.isEmpty
                    && byID[$0.id].flatMap { $0["sectionControlHeadingPath"]?.stringValue } == nil
            }
        }.map(\.element)
        var controls: [String: [Int]] = [:]
        for (position, row) in kept.enumerated() where !row.heading && row.role != "code" {
            guard let node = byID[row.id], let path = node["sectionControlHeadingPath"]?.stringValue,
                  let heading = pathIDs[path], node["overlay"] == byID[heading]?["overlay"] else { continue }
            controls[heading, default: []].append(position)
        }
        var folded = Set<String>()
        for index in kept.indices where kept[index].heading {
            for position in controls[kept[index].id] ?? [] {
                let control = kept[position]
                guard control.cellPath == kept[index].cellPath else { continue }
                let label = control.acts ? "[\(control.label)](\(control.number))" : control.label
                kept[index].label += " · " + label + (control.state.isEmpty ? "" : " [" + control.state.joined(separator: "; ") + "]")
                kept[index].references.formUnion(control.references)
                if control.acts { kept[index].references.insert(control.number) }
                folded.insert(control.id)
            }
            kept[index].repeatedBlock = kept[index].label
        }
        return kept.filter { !folded.contains($0.id) }
    }

    private static func adjacentLinks(_ kept: [Line], _ index: RowIndex) -> [Line] {
        let byID = index.byID, pathIDs = index.pathIDs
        let repeatedBlocks = Dictionary(grouping: kept, by: \.original).filter { $0.value.count > 1 }.keys
        var links: [Line] = []
        for item in kept {
            if let previous = links.last, item.role == "link", previous.role == "link", item.state == previous.state,
               item.section == previous.section, item.cellPath == previous.cellPath,
               !repeatedBlocks.contains(item.original), !repeatedBlocks.contains(previous.original),
               let previousPath = byID[item.id]?["adjacentLinkPath"]?.stringValue, pathIDs[previousPath] == previous.id {
                links[links.count - 1].label += (byID[item.id]?["adjacentLinkGap"]?.stringValue ?? "") + item.label
                links[links.count - 1].original += (byID[item.id]?["adjacentLinkGap"]?.stringValue ?? "") + item.original
                links[links.count - 1].references.formUnion(item.references)
                links[links.count - 1].references.insert(item.number)
                links[links.count - 1].id = item.id
            } else { links.append(item) }
        }
        return links
    }

    private static func joinedProse(_ kept: [Line]) -> [Line] {
        let repeatedProse = Dictionary(grouping: kept, by: \.original).filter { $0.value.count > 1 }.keys
        var joined: [Line] = [], open = false
        for item in kept {
            let plain = item.role == "text" && !item.heading && item.rowPath == nil && !item.acts && item.state.isEmpty
                && item.label.count < 120 && !repeatedProse.contains(item.original)
            if plain, open, joined[joined.count - 1].section == item.section, joined[joined.count - 1].label.count < 240 {
                joined[joined.count - 1].label += " · " + item.label
                joined[joined.count - 1].original += " · " + item.original
                joined[joined.count - 1].references.formUnion(item.references)
                continue
            }
            joined.append(item); open = plain
        }
        return joined
    }

    private static func codeFence(_ text: String, minimum: Int = 3) -> String {
        var longest = 0, run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        return String(repeating: "`", count: max(minimum, longest + 1))
    }

    private static func inlineRendering(_ values: [JSONValue], pathIDs: [String: String], ownID: String) -> (label: String, references: Set<String>) {
        let parts = values.compactMap { value -> [String: JSONValue]? in
            if case .object(let part) = value { return part }; return nil
        }
        var label = "", references = Set<String>(), index = 0
        func prose(_ part: [String: JSONValue]) -> String {
            let raw = part["text"]?.stringValue ?? ""
            if part["code"] == .bool(true) {
                if raw.contains("\n") {
                    let fence = codeFence(raw)
                    return "\n" + fence + "\n" + raw + (raw.hasSuffix("\n") ? "" : "\n") + fence + "\n"
                }
                let fence = codeFence(raw, minimum: 1)
                let padded = raw.hasPrefix("`") || raw.hasSuffix("`")
                    || (raw.hasPrefix(" ") && raw.hasSuffix(" ") && !raw.allSatisfy(\.isWhitespace))
                let pad = padded ? " " : ""
                return fence + pad + raw + pad + fence
            }
            return UntrustedText.neutralized(raw)
        }
        while index < parts.count {
            let part = parts[index], raw = part["text"]?.stringValue ?? ""
            guard !isFootnote(raw), let path = part["elementPath"]?.stringValue, let target = pathIDs[path], target != ownID else {
                label += prose(part); index += 1; continue
            }
            let first = target.hasPrefix("n") ? String(target.dropFirst()) : target
            references.insert(first)
            var words = prose(part), end = index + 1
            if let href = part["href"]?.stringValue {
                while end < parts.count {
                    var next = end, gap = ""
                    while next < parts.count, parts[next]["elementPath"]?.stringValue == nil,
                          (parts[next]["text"]?.stringValue ?? "").allSatisfy(\.isWhitespace) {
                        gap += parts[next]["text"]?.stringValue ?? ""; next += 1
                    }
                    guard next < parts.count, parts[next]["href"]?.stringValue == href,
                          !isFootnote(parts[next]["text"]?.stringValue ?? ""),
                          let nextPath = parts[next]["elementPath"]?.stringValue, let nextID = pathIDs[nextPath] else { break }
                    words += gap + prose(parts[next])
                    references.insert(nextID.hasPrefix("n") ? String(nextID.dropFirst()) : nextID)
                    end = next + 1
                }
            }
            label += "[\(words)](\(first))"; index = end
        }
        return (label, references)
    }

    private static func tableRows(_ items: [Line], byID: [String: [String: JSONValue]]) -> [Line] {
        var result: [Line] = [], index = 0
        while index < items.count {
            guard let row = items[index].rowPath else { result.append(items[index]); index += 1; continue }
            var end = index + 1
            while end < items.count, items[end].rowPath == row { end += 1 }
            var line = items[index], cells: [String] = [], paths: [String: Int] = [:]
            line.role = "row"; line.label = ""; line.state = []; line.references = []
            for item in items[index..<end] {
                line.references.formUnion(item.references)
                if item.acts { line.references.insert(item.number) }
                let path = item.cellPath ?? item.id
                let code = item.role == "code" ? "\n" + codeFence(item.label) + "\n" + item.label
                    + (item.label.hasSuffix("\n") ? "" : "\n") + codeFence(item.label) + "\n" : item.label
                let label = item.acts ? "[\(code)](\(item.number))" : code
                let state = item.state.isEmpty ? "" : " [" + item.state.joined(separator: "; ") + "]"
                if let cell = paths[path] {
                    cells[cell] += (cells[cell].isEmpty ? "" : " · ") + label + state
                } else {
                    paths[path] = cells.count
                    var spans: [String] = []
                    if let value = span(byID[item.id]?["columnSpan"], maximum: 1000) { spans.append("colspan=\(value)") }
                    if let value = span(byID[item.id]?["rowSpan"], maximum: 65534) { spans.append("rowspan=\(value)") }
                    cells.append(label + state + (spans.isEmpty ? "" : " [" + spans.joined(separator: "; ") + "]"))
                }
            }
            line.label = cells.joined(separator: " | ")
            line.original = items[index..<end].map(\.original).joined(separator: " ")
            line.repeatedBlock = line.label
            result.append(line); index = end
        }
        return result
    }

    static func isFootnote(_ prose: String) -> Bool {
        prose.trimmingCharacters(in: .whitespaces).range(of: #"^\[(\d{1,4}|[a-z]{1,2})\]$"#, options: .regularExpression) != nil
    }

    private static func rowState(_ node: [String: JSONValue]) -> [String] {
        var state: [String] = []
        if node["overlay"] == .bool(true) { state.append("overlay") }
        if node["overlayUnknown"] == .bool(true) { state.append("embedding overlay classification unavailable") }
        if node["select"]?.objectValue?["optionsWithheld"] == .bool(true) { state.append("choices withheld: select one by its words") }
        else if case .object(let select)? = node["select"], case .array(let options)? = select["options"] {
            let labels = options.compactMap { value -> String? in
                guard case .object(let option) = value else { return nil }
                let mark = option["selected"] == .bool(true) ? "*" : ""
                let label = option["label"]?.stringValue.map(safe)
                guard let raw = option["value"]?.stringValue else { return label.map { mark + $0 } }
                let optionValue = safe(raw)
                guard let label, label != optionValue else { return mark + optionValue }
                return mark + label + "=" + optionValue
            }
            state.append("options: " + labels.joined(separator: " | "))
        } else if let value = node["value"]?.stringValue, !value.isEmpty,
                  value != "0" || (node["states"].flatMap { if case .object(let f) = $0 { f["editable"] } else { nil } } == .bool(true)) {
            state.append("=\"" + String(safe(value).prefix(120)) + "\"")
        }
        if case .object(let flags)? = node["states"] {
            if node["secret"] != nil { state.append("the user types this") }
            else if JSONValue.stringArray(node["actions"]).contains("clear") { state.append("file: can be cleared; the user chooses it") }
            else if flags["editable"] == .bool(true) { state.append("editable") }
            if flags["disabled"] == .bool(true) { state.append("disabled") }
            if flags["checked"] == .bool(true) { state.append("checked") }
            if flags["checked"] == .bool(false),
               JSONValue.stringArray(node["actions"]).contains("set_checked")
                || ["checkbox", "radio", "switch", "menuitemcheckbox", "menuitemradio"].contains(node["role"]?.stringValue ?? "") {
                state.append("unchecked")
            }
            if flags["selected"] == .bool(true) { state.append("selected") }
            if flags["expanded"] == .bool(true) { state.append("expanded") }
            if flags["expanded"] == .bool(false) { state.append("collapsed") }
        }
        if case .object(let form)? = node["formState"] {
            if form["required"] == .bool(true) { state.append("required") }
            let failures = JSONValue.stringArray(form["failures"]).map(safe)
            if !failures.isEmpty { state.append("invalid: " + failures.joined(separator: ",")) }
        }
        return state
    }

    private static func span(_ value: JSONValue?, maximum: Int) -> Int? {
        guard let number = value?.numberValue(coercingStrings: false, finiteOnly: false), number.isFinite,
              let count = Int(exactly: number), (2...maximum).contains(count) else { return nil }
        return count
    }
}
