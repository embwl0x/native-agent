import Foundation
import NativeAgentShared

// Blueprint: | `ResearchHTMLExtraction.swift` | `ResearchHTMLExtraction`: cancellable HTML extraction |

enum ResearchHTMLExtraction {
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)

    struct Evidence {
        let text: String
        let scriptCharacters: Int
        let scripts: Int
        let canvases: Int
        let bodyCharacters: Int
        let title: String?
        let requiresJavaScript: Bool
    }

    private final class Node {
        let tag: String
        let attributes: [String: String]
        var text = ""
        var children: [Node] = []
        init(_ tag: String, _ attributes: [String: String] = [:]) {
            self.tag = tag; self.attributes = attributes
        }
        func hasClass(_ name: String) -> Bool {
            (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace).contains(Substring(name))
        }
    }

    static func extract(_ html: String, base: URL, decode: (String) throws -> String) throws -> Evidence {
        let (root, linkBase, scriptCharacters, scripts, canvases, title) = try parse(html, base: base, decode: decode)
        let (text, body) = try renderEvidence(root, base: base, linkBase: linkBase)
        let gate = ["enable javascript", "javascript is required", "javascript must be enabled", "turn on javascript"]
            .contains { body.localizedCaseInsensitiveContains($0) }
        return Evidence(text: text, scriptCharacters: scriptCharacters, scripts: scripts,
                        canvases: canvases, bodyCharacters: body.count, title: title, requiresJavaScript: gate)
    }

    private static func parse(_ html: String, base: URL, decode: (String) throws -> String) throws
        -> (root: Node, linkBase: URL, scriptCharacters: Int, scripts: Int, canvases: Int, title: String?) {
        let chars = Array(html), n = chars.count
        let root = Node("document")
        var stack = [root], i = 0
        var scripts = 0, scriptCharacters = 0, canvases = 0
        var linkBase = base, sawBase = false
        var title: String?
        var headOpen = true
        let headTags: Set<String> = ["html", "head", "base", "basefont", "bgsound", "link", "meta", "noframes",
                                     "script", "style", "noscript", "template", "title"]
        func atHead() -> Bool { headOpen && ["document", "html", "head"].contains(stack.last!.tag) }
        func closeHead() {
            headOpen = false
            if stack.last?.tag == "head" { stack.removeLast() }
        }
        let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
        let rawTags: Set<String> = ["script", "style", "noscript"]

        func tagEnd(_ start: Int) throws -> Int? {
            var quote: Character?
            for index in start..<n {
                if index.isMultiple(of: 1_024) { try Task.checkCancellation() }
                let c = chars[index]
                if let q = quote { if c == q { quote = nil } }
                else if c == "\"" || c == "'" { quote = c }
                else if c == ">" { return index }
            }
            return nil
        }
        func attributes(_ start: Int, _ end: Int) throws -> [String: String] {
            var p = start, result: [String: String] = [:]
            while p < end {
                try Task.checkCancellation()
                while p < end && (chars[p].isWhitespace || chars[p] == "/") { p += 1 }
                let keyStart = p
                while p < end && !chars[p].isWhitespace && chars[p] != "=" && chars[p] != "/" { p += 1 }
                guard p > keyStart else { p += 1; continue }
                let key = String(chars[keyStart..<p]).lowercased()
                while p < end && chars[p].isWhitespace { p += 1 }
                var value = ""
                if p < end && chars[p] == "=" {
                    p += 1
                    while p < end && chars[p].isWhitespace { p += 1 }
                    if p < end && (chars[p] == "\"" || chars[p] == "'") {
                        let quote = chars[p]; p += 1
                        let valueStart = p
                        while p < end && chars[p] != quote { p += 1 }
                        value = String(chars[valueStart..<p]); if p < end { p += 1 }
                    } else {
                        let valueStart = p
                        while p < end && !chars[p].isWhitespace { p += 1 }
                        value = String(chars[valueStart..<p])
                    }
                }
                if result[key] == nil { result[key] = try decode(value) }
            }
            return result
        }
        // HTML permits omitted p/li/tr/td closing tags. Close only within their containing scope, so a nested table never closes its outer row.
        func closeOpen(_ names: Set<String>, within boundaries: Set<String>) {
            for index in stack.indices.reversed() {
                if names.contains(stack[index].tag) { stack.removeSubrange(index...); return }
                if boundaries.contains(stack[index].tag) { return }
            }
        }
        while i < n {
            try Task.checkCancellation()
            if chars[i] != "<" || i + 1 == n || !(chars[i + 1].isLetter || "/!?".contains(chars[i + 1])) {
                let start = i
                repeat {
                    if i.isMultiple(of: 1_024) { try Task.checkCancellation() }
                    i += 1
                } while i < n && chars[i] != "<"
                let node = Node("text")
                let decoded = try decode(String(chars[start..<i]))
                if atHead(), decoded.contains(where: { !$0.isWhitespace }) { closeHead() }
                // Source wrapping is whitespace, not a paragraph boundary. Keep boundary spaces so adjacent inline elements join naturally.
                node.text = stack.contains(where: { $0.tag == "pre" }) ? decoded
                    : whitespaceRegex.stringByReplacingMatches(
                        in: decoded, options: [], range: NSRange(decoded.startIndex..., in: decoded), withTemplate: " ")
                stack.last!.children.append(node)
                continue
            }
            if chars[i...].starts(with: ["<", "!", "-", "-"]) {
                i += 4
                while i + 2 < n && !chars[i...].starts(with: ["-", "-", ">"]) {
                    if i.isMultiple(of: 1_024) { try Task.checkCancellation() }; i += 1
                }
                i = min(n, i + 3); continue
            }
            guard let end = try tagEnd(i + 1) else { break } // incomplete markup in a bounded response
            var p = i + 1
            let closing = p < end && chars[p] == "/"
            if closing { p += 1 }
            let start = p
            while p < end && (chars[p].isLetter || chars[p].isNumber || chars[p] == "-") { p += 1 }
            let tag = String(chars[start..<p]).lowercased()
            i = end + 1
            if tag.isEmpty { continue }
            if closing {
                if tag == "head" { headOpen = false }
                if let index = stack.lastIndex(where: { $0.tag == tag }), index > 0 { stack.removeSubrange(index...) }
                continue
            }
            if tag == "body", let head = stack.lastIndex(where: { $0.tag == "head" }) {
                stack.removeSubrange(head...)
            }
            if atHead(), !headTags.contains(tag) { closeHead() }
            if tag == "script" { scripts += 1 }
            if tag == "canvas" { canvases += 1 }
            let headTitle = tag == "title" && atHead()
            if headTitle || rawTags.contains(tag) {
                if chars[end - 1] == "/" { continue }
                let contentStart = i, needle = Array("</" + tag)
                while i < n {
                    if i.isMultiple(of: 1_024) { try Task.checkCancellation() }
                    if chars[i] == "<", i + needle.count <= n,
                       String(chars[i..<(i + needle.count)]).lowercased() == String(needle),
                       i + needle.count == n || chars[i + needle.count].isWhitespace || chars[i + needle.count] == ">" {
                        break
                    }
                    i += 1
                }
                if tag == "script" { scriptCharacters += i - contentStart }
                if headTitle && title == nil {
                    let value = TextNormalization.collapseWhitespace(try decode(String(chars[contentStart..<i])))
                    if !value.isEmpty { title = String(value.prefix(200)) }
                }
                if i < n { i = try tagEnd(i + needle.count).map { $0 + 1 } ?? n }
                continue
            }
            let attrs = try attributes(p, end)
            if tag == "base", !sawBase, stack.contains(where: { $0.tag == "head" }),
               let href = attrs["href"], let url = URL(string: href, relativeTo: base)?.absoluteURL,
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                linkBase = url; sawBase = true
            }
            if tag == "li" { closeOpen(["li"], within: ["ul", "ol"]) }
            if tag == "tr" { closeOpen(["tr"], within: ["table"]) }
            if tag == "td" || tag == "th" { closeOpen(["td", "th"], within: ["tr", "table"]) }
            if ["p", "div", "section", "article", "ul", "ol", "table", "h1", "h2", "h3", "blockquote"].contains(tag) {
                closeOpen(["p"], within: ["td", "th", "div", "section", "article", "body"])
            }
            let node = Node(tag, attrs)
            stack.last!.children.append(node)
            if !voids.contains(tag) && chars[end - 1] != "/" {
                guard stack.count < 512 else {
                    throw NSError(domain: "ResearchHTMLExtraction", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "HTML nesting exceeds 512 levels; no complete page was extracted."])
                }
                stack.append(node)
            }
        }
        return (root, linkBase, scriptCharacters, scripts, canvases, title)
    }

    private static func renderEvidence(_ root: Node, base: URL, linkBase: URL) throws -> (String, String) {
        func excluded(_ node: Node) -> Bool {
            if ["head", "nav", "footer", "svg", "template", "script", "style", "noscript"].contains(node.tag) { return true }
            let attrs = node.attributes
            if attrs["hidden"] != nil || attrs["aria-hidden"]?.lowercased() == "true" { return true }
            if ["navigation", "contentinfo"].contains(attrs["role"]?.lowercased() ?? "") { return true }
            let style = (attrs["style"] ?? "").lowercased().filter { !$0.isWhitespace }
            if style.contains("display:none") || style.contains("visibility:hidden") { return true }
            let tokens = ((attrs["id"] ?? "") + " " + (attrs["class"] ?? "")).lowercased().split(whereSeparator: \.isWhitespace)
            return tokens.contains { ["cookie-banner", "cookie-consent", "cookie-notice", "consent-banner", "onetrust-banner-sdk", "onetrust-consent-sdk",
                "pagetop", "yclinks"].contains(String($0)) }
        }
        func descendants(_ node: Node, matching predicate: (Node) -> Bool) throws -> [Node] {
            try Task.checkCancellation()
            if excluded(node) { return [] }
            if predicate(node) { return [node] }
            return try node.children.flatMap { try descendants($0, matching: predicate) }
        }
        func containsFooter(_ node: Node) throws -> Bool {
            var pending = [node]
            while let next = pending.popLast() {
                try Task.checkCancellation()
                if next.hasClass("yclinks") { return true }
                pending.append(contentsOf: next.children)
            }
            return false
        }
        func link(_ node: Node, _ label: String) -> String {
            guard !label.isEmpty, let href = node.attributes["href"] else { return label }
            let raw = href.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, raw != "#",
                  let url = URL(string: raw, relativeTo: linkBase)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return label }
            let target = url.absoluteString
            if label == target || (label == raw && ["http", "https"].contains(URL(string: label)?.scheme?.lowercased() ?? "")) { return target }
            return label + " → " + target
        }
        let blocks: Set<String> = [
            "address", "article", "aside", "blockquote", "dd", "details", "div", "dl", "dt", "fieldset", "figcaption", "figure",
            "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "ol", "p", "pre", "section", "summary", "table", "tbody", "thead", "tfoot",
            "tr", "ul"
        ]
        let hackerNews = base.host?.lowercased() == "news.ycombinator.com"
        enum Run {
            case prose(String), pre(String)
            var text: String {
                switch self { case .prose(let s), .pre(let s): s }
            }
        }
        func normalized(_ runs: [Run], lines: Bool = false) -> String {
            var out = "", separator: Character?
            func separate() {
                if let separator, !out.isEmpty { out.append(separator) }
                separator = nil
            }
            for run in runs {
                switch run {
                case .pre(let s):
                    if !s.isEmpty { separate(); out += s }
                case .prose(let s):
                    for c in s {
                        if !c.isWhitespace { separate(); out.append(c) }
                        else if lines && c.isNewline { separator = "\n" }
                        else if separator == nil { separator = " " }
                    }
                }
            }
            return out
        }
        func render(_ node: Node, links: Bool = true, inPre: Bool = false) throws -> [Run] {
            try Task.checkCancellation()
            if excluded(node) { return [] }
            if node.tag == "text" { return [.prose(node.text)] }
            if node.tag == "br" { return [.prose("\n")] }
            if node.tag == "img" { return [.prose(node.attributes["alt"] ?? "")] }
            if node.tag == "pre" || inPre {
                let body = try node.children.flatMap { try render($0, links: links, inPre: true) }
                if node.tag == "pre" { return [.prose("\n"), .pre(body.map(\.text).joined()), .prose("\n")] }
                if node.tag == "a" && links { return [.prose(link(node, body.map(\.text).joined()))] }
                return body
            }
            if hackerNews && node.tag == "form" { return [] }
            if hackerNews && (node.hasClass("votelinks") || node.hasClass("sitebit") || node.hasClass("reply")) { return [] }
            let newline: [Run] = [.prose("\n")]
            if hackerNews && node.hasClass("comhead") {
                let byline = try descendants(node, matching: { $0.hasClass("hnuser") || $0.hasClass("age") })
                let names = try byline.map { normalized(try render($0, links: false)) }
                return newline + [.pre(names.joined(separator: " · "))] + newline
            }
            if hackerNews && node.hasClass("comment") {
                return newline + (try node.children.flatMap { try render($0, links: links) }) + newline
            }
            // HN uses a story row followed by its subtext row in a layout table. Emit that pair as one readable item, without vote/profile/hide URLs.
            if hackerNews && ["table", "tbody"].contains(node.tag) {
                var out: [Run] = [], index = 0
                while index < node.children.count {
                    let child = node.children[index]
                    if child.tag == "tr", try containsFooter(child) { index += 1; continue }
                    if child.tag == "tr", child.hasClass("athing"),
                       let title = try descendants(child, matching: { $0.hasClass("titleline") }).first {
                        let rank = try descendants(child, matching: { $0.hasClass("rank") }).first
                        out += newline
                        if let rank { out += [.pre(normalized(try render(rank, links: false))), .prose(" ")] }
                        out += [.pre(normalized(try render(title, links: links)))]
                        var next = index + 1
                        while next < node.children.count && node.children[next].tag == "text" { next += 1 }
                        if next < node.children.count, node.children[next].tag == "tr",
                           let subtext = try descendants(node.children[next], matching: { $0.hasClass("subtext") }).first {
                            let scores = try descendants(subtext, matching: { $0.hasClass("score") })
                            let comments = try descendants(subtext, matching: { $0.tag == "a" }).filter {
                                let label = normalized(try render($0, links: false))
                                return label.contains("comment") || label == "discuss"
                            }
                            let details = try scores.map { normalized(try render($0, links: false)) }
                                + comments.map { normalized(try render($0, links: links)) }
                            if !details.isEmpty { out += [.prose(" ("), .pre(details.joined(separator: ", ")), .prose(")")] }
                            index = next
                        }
                        out += newline
                    } else { out += try render(child, links: links) }
                    index += 1
                }
                return out
            }
            if node.tag == "tr" {
                let nestedTables = try descendants(node, matching: { $0.tag == "table" })
                if hackerNews || !nestedTables.isEmpty {
                    return newline + (try node.children.flatMap { try render($0, links: links) }) + newline
                }
                var cells: [Run] = []
                for child in node.children where child.tag == "td" || child.tag == "th" {
                    let value = Run.pre(normalized(try render(child, links: links)))
                    if !cells.isEmpty { cells.append(.prose(" | ")) }
                    cells.append(value)
                }
                return newline + cells + newline
            }
            let body = try node.children.flatMap { try render($0, links: links) }
            if node.tag == "a" && links { return [.pre(link(node, normalized(body)))] }
            if blocks.contains(node.tag) { return newline + body + newline }
            return body
        }
        let text = normalized(try render(root), lines: true)
        let body = try render(root, links: false).map(\.text).joined()
        return (text, TextNormalization.collapseWhitespace(body))
    }
}
