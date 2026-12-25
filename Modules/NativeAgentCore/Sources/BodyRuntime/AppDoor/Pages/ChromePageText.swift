import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
import PersistenceCore
import SenseCore
// Blueprint: | `ChromePageText.swift` | `ChromePageText`, `VisiblePageText`, `project`, `rows`, `next`, `contentVersion`; shared text, rows and versions |

enum ChromePageText {
    struct VisiblePageText {
        let text: String?
        let rows: [ChromePageMirror.Row]
        let sourceRows: [SourceRow]
        let links: [(title: String, url: String)]
        let hasVisibleRows: Bool
        let gaps: (named: [String], unknown: Bool)
    }

    static func project(_ snapshot: JSONValue, turn: Turn, sourceOnly: Bool = false) -> VisiblePageText {
        let nodes: [JSONValue] = if case .object(let page) = snapshot, case .array(let nodes)? = page["nodes"] { nodes } else { [] }
        let visible = renderedRows(nodes, sourceOnly: sourceOnly)
        let rows = rows(nodes, visible: visible)
        let gaps = readGaps(snapshot.objectValue?["summary"]?.objectValue?["gaps"])
        let page = snapshot.objectValue
        var source: [SourceRow] = [], links: [(title: String, url: String)] = []
        let text: String?
        if sourceOnly {
            let byID = Dictionary(nodes.compactMap { node -> (String, JSONValue)? in
                guard let id = node.objectValue?["nodeId"]?.stringValue else { return nil }
                return (id, node)
            }, uniquingKeysWith: { first, _ in first })
            for line in visible {
                guard let node = byID[line.id]?.objectValue else { continue }
                if line.role == "link", node["text"]?.nonemptyString == nil, node["name"]?.nonemptyString == nil { continue }
                let body = node["text"]?.stringValue ?? ""
                if body.isEmpty && (line.original.isEmpty || (node["textOffset"]?.strictInt ?? 0) > 0) { continue }
                source.append(SourceRow(node, text: body))
            }
            for case .object(let node) in nodes {
                if node["role"] == .string("link"), let url = node["url"]?.nonemptyString {
                    let title = node["name"]?.nonemptyString ?? node["text"]?.nonemptyString ?? url
                    links.append((NativeAppSecretRedactor.redactText(safe(title)), NativeAppSecretRedactor.redactText(safe(url))))
                }
                if let select = node["select"]?.objectValue, select["optionsWithheld"] != .bool(true) {
                    for (index, value) in (select["options"]?.arrayValue ?? []).enumerated() {
                        if let option = value.objectValue, let label = (option["label"] ?? option["value"])?.nonemptyString {
                            source.append(SourceRow(node, text: label, option: index))
                        }
                    }
                }
            }
            if visible.isEmpty, let summary = page?["summary"]?.objectValue?["text"]?.nonemptyString {
                source = [SourceRow([:], text: summary)]
            }
            let words = source.map(\.words).filter { !$0.allSatisfy(\.isWhitespace) }
            text = page?["snapshotId"]?.nonemptyString != nil && page?["nodes"]?.arrayValue != nil ? words.joined(separator: "\n") : nil
        } else { text = render(snapshot, visible: visible, rows: rows, gaps: gaps, turn: turn) }
        let summary = page?["summary"]?.objectValue?["text"]?.stringValue ?? ""
        let hasRows = sourceOnly ? text?.isEmpty == false : (!visible.isEmpty || !summary.allSatisfy(\.isWhitespace))
        return VisiblePageText(text: text, rows: rows, sourceRows: source, links: links, hasVisibleRows: hasRows, gaps: gaps)
    }

    private static func readGaps(_ evidence: JSONValue?) -> (named: [String], unknown: Bool) {
        guard case .array(let entries)? = evidence else { return ([], true) }
        let named = entries.compactMap { entry -> String? in
            guard case .object(let gap) = entry, case .int(let frame)? = gap["frameId"], frame >= 0,
                  let code = gap["code"]?.stringValue, !code.isEmpty, let message = gap["message"]?.stringValue, !message.isEmpty else { return nil }
            return "Read gap: Frame \(frame): " + safe(code) + " — " + safe(message)
        }
        return (named, named.count != entries.count)
    }

    private static func render(_ snapshot: JSONValue, visible: [Line], rows mirrorRows: [ChromePageMirror.Row],
                               gaps: (named: [String], unknown: Bool), turn: Turn) -> String? {
        guard case .object(let page) = snapshot else { return nil }
        if case .object(let document)? = page["document"], document["kind"] == .string("pdf") {
            return safe(page["url"]?.stringValue ?? "")
                + "\nPDF text is unavailable from Chrome's picture reader. The displayed document is returned as a picture."
        }
        guard page["snapshotId"]?.stringValue != nil, case .array(let nodes)? = page["nodes"] else { return nil }
        let title = safe(page["title"]?.stringValue ?? "")
        let url = safe(page["url"]?.stringValue ?? "")
        let fromViewport: Bool = if case .object(let reading)? = page["reading"] { reading["fromViewport"] == .bool(true) } else { false }
        let byNode = Dictionary(mirrorRows.map { ($0.node, $0) }, uniquingKeysWith: { first, _ in first })
        var head = [(title.isEmpty ? "" : title + " — ") + url]
        var where_: [String] = []
        if case .object(let reading)? = page["reading"], case .array(let sections)? = reading["sections"] {
            let headings = visible.filter(\.heading)
            let topLevel = headings.map(\.level).filter { $0 > 1 }.min() ?? 1
            let visibleHeadings = Set(headings.filter { $0.level <= topLevel }.map { safe($0.original) })
            let capturedHeadings = Set(nodes.compactMap { value -> String? in
                guard case .object(let node) = value, node["role"]?.stringValue == "heading" else { return nil }
                return safe(node["name"]?.stringValue ?? node["text"]?.stringValue ?? "")
            })
            let names = sections.compactMap { $0.stringValue.map(safe) }
                .filter { visibleHeadings.contains($0) || !capturedHeadings.contains($0) }.prefix(8)
            if !names.isEmpty { where_.append("Reading: " + names.joined(separator: " · ")) }
        }
        if let wall = accessWall(page) { head.append(wall.sentence) }
        if fromViewport { where_.append("reading from the current viewport outward") }
        if mainContent(page) {
            where_.append(Self.mainContentFound(page) ? "main content (scope page adds the site's nav)"
                : "no main region declared: reading the page without its navigation (scope page adds it)")
        }
        head.append(where_.joined(separator: " · "))
        if nodes.contains(where: { $0.objectValue?["states"]?.objectValue?["blockedByModal"] == .bool(true) }) {
            let names = Set(nodes.flatMap { JSONValue.stringArray($0.objectValue?["states"]?.objectValue?["blockingDialogs"]) }).sorted()
            let dialog = names.isEmpty ? "a dialog" : "the dialog " + names.map { "\"" + safe($0) + "\"" }.joined(separator: ", ")
            head.append("Page content is behind \(dialog); its controls remain blocked. Dialog and overlay rows follow the content.")
        }
        if case .object(let reading)? = page["reading"], reading["pageMoved"] == .bool(true) {
            head.append("The page moved while reading; this is what was read.")
        }
        if let arrival = arrival(page) { head.append(arrival) }
        if let find = page["reading"]?.objectValue?["find"]?.objectValue {
            head.append(find["matched"] == .bool(true)
                ? "Reading from the first observed match for: " + safe(find["text"]?.stringValue ?? "")
                : "No match observed in the rendered material walked for: " + safe(find["text"]?.stringValue ?? "")
                    + ". Unrendered or unwalked content remains unknown.")
        }

        var rows = lines(visible)
        var foot: [String] = []
        if rows.isEmpty, case .object(let summary)? = page["summary"], let prose = summary["text"]?.stringValue {
            rows.append(safe(prose))
        }
        if rows.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            rows = ["No readable content in this window."]
        }
        if case .object(let summary)? = page["summary"], summary["truncated"] == .bool(true) {
            foot.append("Read limited: " + JSONValue.stringArray(summary["truncationReasons"]).map(safe).joined(separator: ", "))
        }
        if case .object(let cursor)? = page["readMore"], let next = next(page, turn: turn) {
            foot.append("Folded: " + safe(cursor["name"]?.stringValue ?? "Remaining page"))
            if let address = next["more"]?.stringValue {
                foot.append("More: " + address + " · app {page: \"site:\(URL(string: url)?.host ?? "")\", item: \"" + address + "\"}")
            }
        } else if page["readMore"] != nil, page["readMore"] != .null {
            foot.append("""
                Folded page is unavailable: Chrome's reader supplied no readable continuation place. raw view · Chrome continuation metadata is incomplete.
                """)
        }
        for case .object(let node) in nodes {
            guard let cursor = node["more"], cursor != .null else { continue }
            guard let args = next(page, cursor: cursor, turn: turn), let address = args["more"]?.stringValue else {
                foot.append("""
                    Folded control is unavailable: Chrome's reader supplied no readable continuation place. raw view · Chrome continuation metadata is \
                    incomplete.
                    """)
                continue
            }
            let id = node["nodeId"]?.stringValue ?? ""
            let row = byNode[id]?.number ?? safe(node["name"]?.stringValue ?? "control")
            foot.append("Folded: remaining content of row " + row)
            foot.append("More for row " + row + ": " + address + " · app {page: \"site:\(URL(string: url)?.host ?? "")\", item: \"" + address + "\"}")
        }
        foot.append(contentsOf: gaps.named)
        if gaps.unknown { foot.append("Read gap metadata is unreadable; coverage is unknown.") }
        if nodes.contains(where: { $0.objectValue?["kind"] == .string("image") }) {
            let tab = page["tabId"]?.scalarText ?? ""
            foot.append("Pictures are available through chrome.look{tab_id: " + tab + "}; this text read contains names and sizes, no pixels.")
        }
        foot.append("""
            Act with node_id: a row number as a string or its label, e.g. chrome.click{node_id: \"73\"}. chrome.fill{fields, submit} · chrome.select{node_id, \
            values} · chrome.scroll{delta_y}; each returns the page.
            """)
        return (head + [""] + rows + [""] + foot).joined(separator: "\n")
    }

    static func stillArriving(_ page: [String: JSONValue]) -> String? {
        page["reading"]?.objectValue?["arrival"]?.objectValue?["missing"]?.nonemptyString
    }

    private static func arrival(_ page: [String: JSONValue]) -> String? {
        if let missing = stillArriving(page) { return safe(missing) }
        if page["rendering"]?.objectValue?["loaded"] == .bool(false) { return "Chrome is still loading resources." }
        guard page["reading"]?.objectValue?["arrival"]?.objectValue?["by"] == .string("same_document_route") else { return nil }
        return "The address changed inside the same page and brought no new content yet; chrome.wait{condition: \"text\", text} returns the page when it does."
    }

    static func next(_ page: [String: JSONValue], cursor: JSONValue? = nil, turn: Turn) -> [String: JSONValue]? {
        let value = cursor ?? page["readMore"]
        guard let value, let address = SenseNativePages.chromeContinuation(page, cursor: value,
            scope: turn.verifiedSessionID ?? "") else { return nil }
        var next: [String: JSONValue] = ["more": .string(address)]
        next["tab_id"] = page["tabId"]
        if case .object(let reading)? = page["reading"] { next["scope"] = reading["scope"] }
        return next
    }

    static func envelope(_ snapshot: JSONValue, rendered: String, projection: VisiblePageText, turn: Turn) throws -> JSONValue {
        guard case .object(let page) = snapshot else { return .string(rendered) }
        let nodes: [JSONValue] = if case .array(let nodes)? = page["nodes"] { nodes } else { [] }
        let byNode = Dictionary(projection.rows.map { ($0.node, $0) }, uniquingKeysWith: { first, _ in first })
        let elementMore: [JSONValue] = nodes.compactMap { value in
            guard case .object(let node) = value, let cursor = node["more"],
                  let args = next(page, cursor: cursor, turn: turn) else { return nil }
            let row = node["nodeId"]?.stringValue.flatMap { byNode[$0] }
            return .object(["node_id": row?.number.map(JSONValue.string) ?? row.map { .string($0.label) } ?? .null, "next": .object(args)])
        }
        let nextPage = next(page, turn: turn)
        var fields: [String: JSONValue] = ["text": .string(rendered),
            "url": page["url"] ?? .null, "title": page["title"] ?? .null,
            "snapshot_id": page["snapshotId"] ?? .null, "captured_at": page["capturedAt"] ?? .null,
            "bytes": .int(Int64(rendered.utf8.count)), "has_more": .bool(nextPage != nil || !elementMore.isEmpty)]
        if let rendering = page["rendering"] { fields["rendering"] = rendering }
        if let find = page["reading"]?.objectValue?["find"] { fields["find"] = find }
        fields.merge(coverage(page, projection: projection, hasNext: nextPage != nil)) { _, new in new }
        if !elementMore.isEmpty { fields["element_more"] = .array(elementMore) }
        fields["version"] = .string(try contentVersion(page))
        if fields["next"] == nil { fields["next"] = nextPage.map(JSONValue.object) ?? elementMore.first?.objectValue?["next"] }
        return .object(fields)
    }

    static func coverage(_ page: [String: JSONValue], projection: VisiblePageText, hasNext: Bool) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["ok": .bool(true)]
        if case .array? = page["nodes"] {
            let summary = page["summary"]?.objectValue
            fields["node_count"] = summary?["nodeCount"]
            let hasContent = projection.hasVisibleRows
            if !hasContent { fields.removeValue(forKey: "ok") }
            let finding = page["reading"]?.objectValue?["find"]?.objectValue
            if !projection.gaps.named.isEmpty || hasContent && projection.gaps.unknown { fields["status"] = .string("partial") }
            else if !hasContent { fields["status"] = .string("empty_window") }
            else if summary?["truncated"] == .bool(true), !pagedTruncation(summary?["truncationReasons"], hasNext: hasNext) {
                fields["status"] = .string("partial")
            }
            else { fields["status"] = .string(stillArriving(page) == nil ? "completed" : "partial") }
            fields["still_arriving"] = stillArriving(page).map(JSONValue.string)
            fields["gaps"] = summary?["gaps"]
            if !hasContent {
                fields["reason"] = .string(finding != nil ? "find_not_observed" : "read_window_empty")
                if case .object(let document)? = page["document"], document["kind"] == .string("image") {
                    fields["next"] = .string("This tab is a picture: chrome.look shows it.")
                }
            }
            if let wall = accessWall(page) {
                fields["ok"] = .bool(false)
                fields["status"] = .string("blocked")
                fields["reason"] = .string(wall.kind)
                fields["error"] = .string(wall.sentence)
                fields["access"] = page["access"]
            }
            fields["truncated"] = summary?["truncated"]
            fields["truncation_reasons"] = summary?["truncationReasons"]
            if case .object(let reading)? = page["reading"] {
                fields["page_moved"] = reading["pageMoved"] ?? .bool(false)
                if reading["pageMoved"] == .bool(true), fields["status"] == .string("completed") { fields["status"] = .string("partial") }
            }
        }
        return fields
    }

    private static func pagedTruncation(_ reasons: JSONValue?, hasNext: Bool) -> Bool {
        guard hasNext, case .array(let limits)? = reasons, !limits.isEmpty else { return false }
        return limits.allSatisfy { [.string("node_limit"), .string("text_limit"), .string("frame_limit"), .string("encoded_size_limit"), .string("walk_limit")].contains($0) }
    }

    static func contentVersion(_ page: [String: JSONValue]) throws -> String {
        func anonymous(_ anchor: JSONValue?) -> JSONValue? {
            guard case .object(var fields)? = anchor else { return anchor }
            fields.removeValue(forKey: "identity")
            return .object(fields)
        }
        func unanchored(_ continuation: JSONValue?) -> JSONValue? {
            guard case .object(var fields)? = continuation, fields["anchor"] != nil else { return continuation }
            fields["anchor"] = anonymous(fields["anchor"])
            return .object(fields)
        }
        let contentNodes: JSONValue
        if case .array(let nodes)? = page["nodes"] {
            contentNodes = .array(nodes.map { value in
                guard case .object(var node) = value else { return value }
                node = node.filter { !["elementIdentity", "bounds"].contains($0.key) }
                if node["readAnchor"] != nil { node["readAnchor"] = anonymous(node["readAnchor"]) }
                if node["more"] != nil { node["more"] = unanchored(node["more"]) }
                return .object(node)
            })
        } else { contentNodes = .null }
        let encoded = try JSONValue.object(["url": page["url"] ?? .null, "title": page["title"] ?? .null,
            "nodes": contentNodes, "readMore": unanchored(page["readMore"]) ?? .null,
            "document": page["document"] ?? .null,
            "gaps": page["summary"]?.objectValue?["gaps"] ?? .null]).serialize(pretty: false)
        return SHA256Hex.of(Data(encoded.utf8))
    }

    private static func rows(_ nodes: [JSONValue], visible: [Line]) -> [ChromePageMirror.Row] {
        let numbers = Set(visible.map(\.number) + visible.flatMap { $0.references })
        return nodes.compactMap { value -> ChromePageMirror.Row? in
            guard case .object(let node) = value, let id = node["nodeId"]?.stringValue else { return nil }
            let (role, label) = roleAndLabel(node)
            let number = id.hasPrefix("n") ? String(id.dropFirst()) : id
            return .init(node: id, role: role, label: safe(label), acts: Set(JSONValue.stringArray(node["actions"])),
                         number: numbers.contains(number) ? number : nil, actionBlock: actionBlock(node),
                         names: [node["name"]?.stringValue, node["text"]?.stringValue].compactMap { $0.map(safe) }.filter { !$0.isEmpty },
                         element: node["elementIdentity"]?.stringValue, place: place(node))
        }
    }

    private static func place(_ node: [String: JSONValue]) -> ChromePageMirror.Place? {
        guard case .int(let frame)? = node["frameId"], let document = node["frameDocumentId"]?.stringValue else { return nil }
        let form = node["form"]?.objectValue
        return .init(frame: frame, document: document, origin: node["frameOrigin"]?.stringValue,
                     path: form?["path"]?.stringValue, key: form?["key"]?.stringValue, name: safe(form?["name"]?.stringValue ?? ""), section: safe(form?["section"]?.stringValue ?? ""))
    }

    static func identity(_ node: [String: JSONValue]) -> String? {
        node["elementIdentity"]?.nonemptyString.map { (node["frameDocumentId"]?.nonemptyString ?? "") + "/" + $0 }
    }

    static func actionBlock(_ node: [String: JSONValue]) -> ChromePageMirror.ActionBlock? {
        let states = node["states"]?.objectValue
        if states?["blockedByModal"] == .bool(true) {
            let names = JSONValue.stringArray(states?["blockingDialogs"]).map { "\"" + safe($0) + "\"" }
            let dialog = names.isEmpty ? "a modal dialog" : "the modal dialog " + names.joined(separator: ", ")
            return .init(code: "modal_target_required", reason: "Blocked by \(dialog).")
        }
        if node["visible"] == .bool(false) {
            return .init(code: "node_not_visible", reason: "This row was not visible in the page read.")
        }
        if let secret = node["secret"]?.stringValue {
            return .init(code: "protected_field", reason: "This is a \(secret == "code" ? "one-time code" : "password") field: "
                + "the user types it themself in Chrome.")
        }
        if states?["disabled"] == .bool(true) {
            return .init(code: "node_disabled", reason: "This row is disabled.")
        }
        return nil
    }

    private static func roleAndLabel(_ node: [String: JSONValue]) -> (String, String) {
        if node["preformatted"] == .bool(true) { return ("code", node["text"]?.stringValue ?? "") }
        if node["time"] == .bool(true) { return ("text", safe(node["text"]?.stringValue ?? "")) }
        var role = safe(node["role"]?.stringValue ?? node["kind"]?.stringValue ?? "")
        if node["kind"]?.stringValue == "image" { role = "image" }
        if role == "other" || role.isEmpty { role = "text" }
        if role == "heading", let level = node["level"]?.numberValue(coercingStrings: false, finiteOnly: false) { role = "h\(Int(level))" }
        let name = safe(node["name"]?.stringValue ?? "")
        let body = safe(node["text"]?.stringValue ?? "")
        var label = Self.label(name: name, body: body)
        if label.isEmpty, role == "link", let url = node["url"]?.stringValue { label = safe(url) }
        return (role, label)
    }

    private struct Line {
        var number: String; var id: String; var role: String; var label: String
        var state: [String]; var acts: Bool; var references: Set<String>
        var original: String; var heading: Bool; var level: Int; var section: Int
        var rowPath: String?; var cellPath: String?
        var repeatedBlock: String? = nil
    }

    private static func lines(_ visible: [Line]) -> [String] {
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

    private static func renderedRows(_ nodes: [JSONValue], sourceOnly: Bool) -> [Line] {
        var labels: [String: String] = [:], parents: [String: String] = [:], items: [Line] = []
        var pathIDs: [String: String] = [:]
        var byID: [String: [String: JSONValue]] = [:]
        var linkChildren: [String: [[String: JSONValue]]] = [:]
        for case .object(let node) in nodes {
            if let path = node["contentLinkPath"]?.stringValue,
               node["inline"] != .bool(true) || node["role"]?.stringValue == "heading",
               !safe(node["text"]?.stringValue ?? "").isEmpty {
                linkChildren[path, default: []].append(node)
            }
            guard let id = node["nodeId"]?.stringValue else { continue }
            byID[id] = node
            if let path = node["elementPath"]?.stringValue { pathIDs[path] = id }
            if let parent = node["parentNodeId"]?.stringValue { parents[id] = parent }
        }
        var contentLinks: [String: String] = [:]
        for case .object(let link) in nodes where link["childTextName"] == .bool(true) {
            guard let id = link["nodeId"]?.stringValue, let path = link["elementPath"]?.stringValue else { continue }
            let children = linkChildren[path] ?? []
            let childIDs = Set(children.compactMap { $0["nodeId"]?.stringValue })
            let blocks = children.filter { child in
                var parent = child["parentNodeId"]?.stringValue
                while let key = parent, key != id {
                    if childIDs.contains(key) { return false }
                    parent = parents[key]
                }
                return true
            }
            guard !blocks.isEmpty, safe(blocks.compactMap { $0["text"]?.stringValue }.joined(separator: " ")) == safe(link["text"]?.stringValue ?? ""),
                  let target = (blocks.first { $0["role"]?.stringValue == "heading" } ?? blocks.first).flatMap({ $0["nodeId"]?.stringValue }) else { continue }
            contentLinks[id] = target
        }
        var headingNames = Set<String>(), headingChild: [String: String] = [:], linkPaths = Set<String>()
        for case .object(let node) in nodes where node["role"]?.stringValue == "link" { if let path = node["elementPath"]?.stringValue { linkPaths.insert(
            path) } }
        for case .object(let node) in nodes where node["role"]?.stringValue == "heading" {
            let name = safe(node["name"]?.stringValue ?? node["text"]?.stringValue ?? "")
            guard !name.isEmpty else { continue }
            headingNames.insert(name)
            if let parent = node["parentNodeId"]?.stringValue { headingChild[parent] = name }
        }
        var section = 0
        for case .object(let node) in nodes {
            guard let id = node["nodeId"]?.stringValue else { continue }
            let (role, original) = roleAndLabel(node)
            let heading = node["role"]?.stringValue == "heading"
            if heading { section += 1 }
            if contentLinks[id] != nil { continue }
            let ownActs = !Set(JSONValue.stringArray(node["actions"])).isDisjoint(with: ["click", "fill", "type", "select", "set_checked", "keypress"])
            if role == "landmark", !ownActs, headingNames.contains(safe(node["name"]?.stringValue ?? "")) {
                let whole = safe(node["text"]?.stringValue ?? "")
                if whole.isEmpty || whole == safe(node["name"]?.stringValue ?? "") { continue }
            }
            if !role.hasPrefix("h"), !ownActs, let heading = headingChild[id],
               case .array(let parts)? = node["inlineText"], !parts.isEmpty {
                let prose = parts.compactMap { value -> String? in
                    guard case .object(let part) = value, !linkPaths.contains(part["elementPath"]?.stringValue ?? "") else { return nil }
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
            for (link, target) in contentLinks where target == id {
                let number = link.hasPrefix("n") ? String(link.dropFirst()) : link
                label = "[\(label)](\(number))"; references.insert(number)
            }
            labels[id] = original
            if let parent = node["parentNodeId"]?.stringValue { parents[id] = parent }
            let acts = !Set(JSONValue.stringArray(node["actions"])).isDisjoint(with: ["click", "fill", "type", "select", "set_checked", "keypress"])
            var state = rowState(node)
            for (link, target) in contentLinks where target == id {
                for flag in rowState(byID[link] ?? [:]) where !state.contains(flag) { state.append(flag) }
            }
            if !acts, state.isEmpty, let ownerPath = node["textOwnerPath"]?.stringValue,
               let owner = pathIDs[ownerPath], let ownerNode = byID[owner] {
                if ownerNode["preformatted"] == .bool(true) || ownerNode["time"] == .bool(true)
                    || safe(ownerNode["text"]?.stringValue ?? "").contains(safe(node["text"]?.stringValue ?? "")) { continue }
            }
            if label.isEmpty, state.isEmpty, !acts, node["kind"]?.stringValue != "cell" { continue }
            if node["inline"] == .bool(true), !acts, state.isEmpty,
               let parent = node["parentNodeId"]?.stringValue, let parentLabel = labels[parent], parentLabel.contains(original) { continue }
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
            if repeated && !item.heading && item.cellPath == nil && item.role != "code" { continue }
            kept.append(item)
        }
        if sourceOnly { return kept }
        kept = kept.enumerated().filter { index, item in
            guard item.heading, !item.acts, item.references.isEmpty else { return true }
            return kept.dropFirst(index + 1).prefix { !$0.heading || $0.level > item.level }.contains {
                (!$0.heading || !$0.references.isEmpty) && !$0.label.isEmpty
                    && byID[$0.id].flatMap { $0["sectionControlHeadingPath"]?.stringValue } == nil
            }
        }.map(\.element)
        let headingIDs = Set(kept.filter(\.heading).map(\.id))
        var folded = Set<String>()
        for index in kept.indices where kept[index].heading {
            let headingID = kept[index].id
            for control in kept where byID[control.id].flatMap({ $0["sectionControlHeadingPath"]?.stringValue }).flatMap({ pathIDs[$0] }) == headingID
                && byID[control.id]?["overlay"] == byID[headingID]?["overlay"] {
                guard !control.heading else { continue }
                let label = control.acts ? "[\(control.label)](\(control.number))" : control.label
                kept[index].label += " · " + label + (control.state.isEmpty ? "" : " [" + control.state.joined(separator: "; ") + "]")
                kept[index].references.formUnion(control.references)
                if control.acts { kept[index].references.insert(control.number) }
                folded.insert(control.id)
            }
        }
        for index in kept.indices where kept[index].heading { kept[index].repeatedBlock = kept[index].label }
        kept.removeAll { folded.contains($0.id) && !headingIDs.contains($0.id) }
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
        kept = tableRows(links, byID: byID, pathIDs: pathIDs)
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

    static func rowRanges(_ lines: [String]) -> [Range<Int>] {
        var result: [Range<Int>] = [], start: Int?, fence: String?, multiline = false
        for (index, line) in lines.enumerated() {
            if let delimiter = fence {
                if line == delimiter || line.hasPrefix(delimiter + "  [") {
                    fence = nil
                    if let current = start, lines[current].hasSuffix("  code") {
                        result.append(current..<(index + 1)); start = nil; multiline = false
                    }
                }
                continue
            }
            if start != nil, line.range(of: #"^`{3,}$"#, options: .regularExpression) != nil {
                fence = line; multiline = true; continue
            }
            if line.range(of: #"^\s*\d+  "#, options: .regularExpression) != nil {
                if let start { result.append(start..<index) }
                start = index; multiline = false
            } else if let current = start, line.isEmpty || !multiline {
                result.append(current..<index); start = nil; multiline = false
            }
        }
        if let start { result.append(start..<lines.count) }
        return result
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

    private static func tableRows(_ items: [Line], byID: [String: [String: JSONValue]], pathIDs: [String: String]) -> [Line] {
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
                    let ownText = safe(byID[pathIDs[path] ?? ""]?["text"]?.stringValue ?? "")
                    let childText = safe(byID[item.id]?["text"]?.stringValue ?? "")
                    if !item.acts && item.state.isEmpty && !childText.isEmpty && ownText.contains(childText) { continue }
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
                guard case .object(let option) = value, let raw = option["value"]?.stringValue else { return nil }
                let optionValue = safe(raw)
                let shown = safe(option["label"]?.stringValue ?? raw)
                let mark = option["selected"] == .bool(true) ? "*" : ""
                return mark + (shown == optionValue ? optionValue : shown + "=" + optionValue)
            }
            let shown = select["optionOffset"] == nil ? 30 : labels.count
            state.append("options: " + labels.prefix(shown).joined(separator: " | ")
                + (labels.count > shown ? " | +\(labels.count - shown)" : ""))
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

    private static func mainContentFound(_ page: [String: JSONValue]) -> Bool {
        if case .object(let reading)? = page["reading"] { return reading["mainContentAvailable"] == .bool(true) }
        return false
    }

    private static func mainContent(_ page: [String: JSONValue]) -> Bool {
        if case .object(let reading)? = page["reading"] { return reading["scope"] == .string("main_content") }
        return false
    }

    private static func span(_ value: JSONValue?, maximum: Int) -> Int? {
        guard let number = value?.numberValue(coercingStrings: false, finiteOnly: false), number.isFinite,
              let count = Int(exactly: number), (2...maximum).contains(count) else { return nil }
        return count
    }

    static func safe(_ raw: String) -> String {
        UntrustedText.neutralized(raw.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }
}
