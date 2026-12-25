import Foundation
import NativeAgentShared

// Blueprint: | `ResearchHTMLExtraction.swift` | Scan decoded UTF-8 once, settling open elements into reading order |

final class ResearchHTMLExtraction {
    struct Evidence {
        let text: String
        let scriptCharacters: Int
        let scripts: Int
        let canvases: Int
        let bodyCharacters: Int
        let title: String?
        let requiresJavaScript: Bool
        let readingOrder: [(part: String, characters: Int)]
        let refresh: URL?
    }

    private let bytes: [UInt8]
    private let base: URL
    private var index = 0
    private var headOpen = true
    private var refresh: URL?
    private var title: String?
    private var scripts = 0, scriptCharacters = 0, canvases = 0
    private var stack: [Element] = []
    private let page: Page
    private var atHead: Bool { headOpen && (stack.isEmpty || stack.last?.tag == "html" || stack.last?.tag == "head") }

    init(_ html: String, base: URL) {
        bytes = Array(html.utf8)
        self.base = base
        page = Page(base: base)
    }

    private static let headTags: Set<String> = ["html", "head", "base", "basefont", "bgsound", "link", "meta", "noframes",
                                                "script", "style", "noscript", "template", "title"]
    private static let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
    private static let attributes: Set<String> = ["role", "hidden", "aria-hidden", "style", "class", "id", "itemprop", "href", "hreflang", "alt",
                                                  "content", "http-equiv"]

    private func advance() throws {
        index += 1
        if index.isMultiple(of: 8192) { try Task.checkCancellation() }
    }

    private func space(_ c: UInt8) -> Bool { c == 32 || (9...13).contains(c) }
    private func letter(_ c: UInt8) -> Bool { (97...122).contains(c | 32) }

    private func skipSpaces() throws {
        while index < bytes.count && space(bytes[index]) { try advance() }
    }

    private func readTag() throws -> (tag: String, closing: Bool, single: Bool, attrs: [String: String])? {
        index += 1
        let closing = bytes[index] == 47
        if closing { index += 1 }
        let name = index
        while index < bytes.count && (letter(bytes[index]) || (48...57).contains(bytes[index]) || bytes[index] == 45) { try advance() }
        let tag = String(decoding: bytes[name..<index], as: UTF8.self).lowercased()
        var attrs: [String: String] = [:]
        while index < bytes.count {
            let c = bytes[index]
            if c == 62 {
                index += 1
                return (tag, closing, bytes[index - 2] == 47, attrs)
            }
            if space(c) || c == 47 || c == 61 { try advance(); continue }
            let keyStart = index
            while index < bytes.count && !space(bytes[index]) && ![47, 61, 62].contains(bytes[index]) { try advance() }
            let key = String(decoding: bytes[keyStart..<index], as: UTF8.self).lowercased()
            try skipSpaces()
            var range = index..<index
            if index < bytes.count, bytes[index] == 61 {
                index += 1
                try skipSpaces()
                if index < bytes.count, bytes[index] == 34 || bytes[index] == 39 {
                    let quote = bytes[index]
                    index += 1
                    let start = index
                    while index < bytes.count && bytes[index] != quote { try advance() }
                    range = start..<index
                    if index < bytes.count { index += 1 }
                } else {
                    let start = index
                    while index < bytes.count && !space(bytes[index]) && bytes[index] != 62 { try advance() }
                    range = start..<index
                }
            }
            if Self.attributes.contains(key), attrs[key] == nil {
                attrs[key] = try ResearchClient.decodeHTMLEntities(String(decoding: bytes[range], as: UTF8.self))
            }
        }
        return nil
    }

    private func raw(_ tag: String) throws {
        let start = index, needle = Array(("</" + tag).utf8)
        while index < bytes.count {
            let end = index + needle.count
            if bytes[index] == 60, end <= bytes.count,
               end == bytes.count || space(bytes[end]) || bytes[end] == 62,
               bytes[index..<end].elementsEqual(needle, by: { $0 | 32 == $1 | 32 }) { break }
            try advance()
        }
        if tag == "script" { scriptCharacters += String(decoding: bytes[start..<index], as: UTF8.self).count }
        if tag == "title", title == nil {
            let value = TextNormalization.collapseWhitespace(try ResearchClient.decodeHTMLEntities(String(decoding: bytes[start..<index], as: UTF8.self)))
            if !value.isEmpty { title = String(value.prefix(200)) }
        }
        if index < bytes.count { _ = try readTag() }
    }

    private func close(_ names: Set<String>, within boundaries: Set<String> = []) {
        for i in stack.indices.reversed().prefix(512) {
            if boundaries.contains(stack[i].tag) { return }
            if names.contains(stack[i].tag) {
                while stack.count > i { page.finish(stack.removeLast()) }
                return
            }
        }
    }

    private func closeHead() {
        headOpen = false
        if stack.last?.tag == "head" { close(["head"]) }
    }

    private func opening(_ tag: String, _ attrs: [String: String], single: Bool) throws {
        if tag == "body" { close(["head"]) }
        if atHead && !Self.headTags.contains(tag) { closeHead() }
        if tag == "script" { scripts += 1 }
        if tag == "canvas" { canvases += 1 }
        if (tag == "title" && atHead) || ["script", "style", "noscript"].contains(tag) {
            if !single { try raw(tag) }
            return
        }
        if atHead, tag == "meta", refresh == nil, attrs["http-equiv"]?.lowercased() == "refresh",
           let content = attrs["content"], let marker = content.range(of: #"url\s*=\s*"#, options: [.regularExpression, .caseInsensitive]) {
            let target = content[marker.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "'\"").union(.whitespacesAndNewlines))
            refresh = Self.destination(target, base: base)
        }
        if tag == "base", atHead, page.linkBase == nil, let href = attrs["href"] {
            page.linkBase = Self.destination(href, base: base)
        }
        if tag == "li" { close(["li"], within: ["ul", "ol"]) }
        if tag == "tr" { close(["tr"], within: ["table"]) }
        if tag == "td" || tag == "th" { close(["td", "th"], within: ["tr", "table"]) }
        if tag == "dt" || tag == "dd" { close(["dt", "dd"], within: ["dl"]) }
        if tag == "option" { close(["option"], within: ["select"]) }
        if ["p", "div", "section", "article", "ul", "ol", "table", "h1", "h2", "h3", "blockquote"].contains(tag) {
            close(["p"], within: ["td", "th", "div", "section", "article", "body"])
        }
        let element = try page.begin(tag, attrs, parent: stack.last)
        if single || Self.voids.contains(tag) { page.finish(element); return }
        stack.append(element)
    }

    static func destination(_ value: String, base: URL) -> URL? {
        guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    func extract() throws -> Evidence {
        while index < bytes.count {
            try Task.checkCancellation()
            if bytes[index] != 60 || index + 1 == bytes.count || !(letter(bytes[index + 1]) || [47, 33, 63].contains(bytes[index + 1])) {
                let start = index
                repeat { try advance() } while index < bytes.count && bytes[index] != 60
                let text = try ResearchClient.decodeHTMLEntities(String(decoding: bytes[start..<index], as: UTF8.self))
                if atHead, text.contains(where: { !$0.isWhitespace }) { closeHead() }
                try page.write(text, in: stack.last)
            } else if bytes[index...].starts(with: [60, 33, 45, 45]) {
                index += 4
                while index < bytes.count && !bytes[index...].starts(with: [45, 45, 62]) { try advance() }
                index = min(bytes.count, index + 3)
            } else if let (tag, closing, single, attrs) = try readTag(), !tag.isEmpty {
                if closing {
                    if tag == "head" { headOpen = false }
                    close([tag])
                } else { try opening(tag, attrs, single: single) }
            }
        }
        while let element = stack.popLast() { page.finish(element) }
        let (text, order) = try page.assembled()
        let gate = ["enable javascript", "javascript is required", "javascript must be enabled", "turn on javascript"]
            .contains { page.body.localizedCaseInsensitiveContains($0) }
        return Evidence(text: text, scriptCharacters: scriptCharacters, scripts: scripts, canvases: canvases,
                        bodyCharacters: page.body.count, title: title, requiresJavaScript: gate, readingOrder: order, refresh: refresh)
    }
}
