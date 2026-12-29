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
        lazy var byNode = Dictionary(mirrorRows.map { ($0.node, $0) }, uniquingKeysWith: { first, _ in first })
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
        if let ended = page["reading"]?.objectValue?["navigationEnded"]?.nonemptyString { head.append(safe(ended)) }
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
            node_id is a row or name. chrome.click{node_id:"Mute",role:"button",near:"Call bar"} · chrome.fill{fields,submit} · chrome.select{node_id,values} · chrome.scroll{delta_y}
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
        lazy var byNode = Dictionary(projection.rows.map { ($0.node, $0) }, uniquingKeysWith: { first, _ in first })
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
        fields["tab_id"] = page["tabId"]
        fields["document_id"] = page["documentId"]
        fields["scope"] = page["reading"]?.objectValue?["scope"]
        fields["viewport_id"] = page["reading"]?.objectValue?["viewportObservationId"]?.nonemptyString.map(JSONValue.string)
        fields["navigation_ended"] = page["reading"]?.objectValue?["navigationEnded"]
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
        var rendered: [String: String] = [:]
        for line in visible {
            rendered[line.number] = line.number
            for number in line.references where rendered[number] == nil { rendered[number] = line.number }
        }
        return nodes.compactMap { value -> ChromePageMirror.Row? in
            guard case .object(let node) = value, let id = node["nodeId"]?.stringValue else { return nil }
            let (role, label) = roleAndLabel(node)
            let number = id.hasPrefix("n") ? String(id.dropFirst()) : id
            return .init(node: id, role: role, label: safe(label), acts: Set(JSONValue.stringArray(node["actions"])),
                         number: rendered[number] == nil ? nil : number, renderedNumber: rendered[number], actionBlock: actionBlock(node),
                         names: [node["name"]?.stringValue, node["text"]?.stringValue].compactMap { $0.map(safe) }.filter { !$0.isEmpty },
                         nearby: node["near"]?.stringValue.map(safe), accountContext: node["accountContext"]?.nonemptyString,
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

    static func roleAndLabel(_ node: [String: JSONValue]) -> (String, String) {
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

    private static func mainContentFound(_ page: [String: JSONValue]) -> Bool {
        if case .object(let reading)? = page["reading"] { return reading["mainContentAvailable"] == .bool(true) }
        return false
    }

    private static func mainContent(_ page: [String: JSONValue]) -> Bool {
        if case .object(let reading)? = page["reading"] { return reading["scope"] == .string("main_content") }
        return false
    }

    static func safe(_ raw: String) -> String {
        UntrustedText.neutralized(raw.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }
}
