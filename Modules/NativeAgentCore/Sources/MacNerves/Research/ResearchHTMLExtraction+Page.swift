import Foundation

// Blueprint: | `ResearchHTMLExtraction+Page.swift` | Lay out source bytes and record only the ranges that may move |

extension ResearchHTMLExtraction {
    final class Element {
        let tag: String
        let start: Int
        let letters: Int
        let hidden: Bool
        let pre: Bool
        let linked: Bool
        let block: Bool
        var href: String?
        var list: List?
        var news: String?
        var newsPart = false
        var cells = 0

        init(_ tag: String, start: Int, letters: Int, hidden: Bool, parent: Element?, link: Bool, block: Bool) {
            self.tag = tag
            self.start = start
            self.letters = letters
            self.hidden = hidden
            self.pre = tag == "pre" || parent?.pre == true
            self.linked = link || parent?.linked == true
            self.block = block
            self.list = parent?.list
            self.news = parent?.news
        }
    }

    final class List {
        var count = 0
        var language: String?
        var multilingual = false
        var missing = false

        func link(_ lang: String?) {
            count += 1
            guard let lang else { missing = true; return }
            if let language, language != lang { multilingual = true }
            language = lang
        }

        var onlyLinks: Bool { count >= 5 || (multilingual && !missing) }
    }

    final class Region {
        let root: Element
        var end = 0
        var reachedProse = false
        var lists: [Range<Int>] = []
        var trailing: [Range<Int>] = []
        var trailingLetters = 0
        var opening: [Range<Int>] = []
        var candidate: Element?
        var settled = false
        var after: Int?
        var tableHasParagraph = false

        init(_ element: Element) { root = element }

        func begin(_ element: Element, note: Bool) {
            guard !settled, candidate == nil else { return }
            switch element.tag {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                opening.removeAll()
                candidate = element
            case "p", "ul", "ol", "dl", "blockquote", "pre", "table", "figure", "aside":
                candidate = element
            default: if note { candidate = element }
            }
        }

        func finish(_ element: Element, letters: Int, at end: Int) {
            let span = element.start..<end
            let long = letters >= 80
            if long, ["p", "blockquote", "pre", "dd"].contains(element.tag) { reachedProse = true }
            if letters == 0, ["ul", "ol"].contains(element.tag), element.list?.onlyLinks == true {
                if reachedProse {
                    if trailingLetters != element.letters { trailing.removeAll() }
                    trailingLetters = element.letters
                    while let last = trailing.last, last.lowerBound >= element.start { trailing.removeLast() }
                    trailing.append(span)
                } else {
                    while let last = lists.last, last.lowerBound >= element.start { lists.removeLast() }
                    lists.append(span)
                }
            }
            if candidate?.tag == "table", element.tag == "p", long { tableHasParagraph = true }
            guard candidate === element else { return }
            candidate = nil
            switch element.tag {
            case "p":
                if long {
                    settled = true
                    if !element.linked { after = end }
                }
            case "ul", "ol", "dl", "blockquote", "pre": settled = letters > 0
            case "h1", "h2", "h3", "h4", "h5", "h6": break
            case "table" where tableHasParagraph: settled = true
            default: opening.append(span)
            }
        }
    }

    final class Page {
        private static let blocks: Set<String> = [
            "address", "article", "aside", "blockquote", "dd", "details", "div", "dl", "dt", "fieldset", "figcaption", "figure",
            "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "ol", "p", "pre", "section", "summary", "table", "tbody", "thead", "tfoot",
            "tr", "ul"
        ]
        private static let omitted: Set<String> = ["cookie-banner", "cookie-consent", "cookie-notice", "consent-banner",
                                                    "onetrust-banner-sdk", "onetrust-consent-sdk", "pagetop", "yclinks"]
        private let base: URL
        private let news: Bool
        var linkBase: URL?
        private var output: [UInt8] = []
        private var pending: UInt8?
        private(set) var body = ""
        private var bodySpace = false
        private var letters = 0, articleLetters = 0
        private var active: [Region] = []
        private var main: Region?
        private var articles: [Region] = []
        private var article: Region?
        private var byline = false, details = false
        private var linked = 0, unlinked = 0

        init(base: URL) {
            self.base = base
            news = base.host?.lowercased() == "news.ycombinator.com"
        }

        private func separate(_ byte: UInt8 = 10) {
            if pending != 10 { pending = byte }
            bodySpace = true
        }

        private func flush() {
            if let pending, !output.isEmpty { output.append(pending) }
            pending = nil
        }

        func write(_ text: String, in parent: Element?, alt: Bool = false) throws {
            guard parent?.hidden != true, parent?.news != "comhead", parent?.news != "subtext" else { return }
            let count = !alt && parent?.linked != true
            let pre = parent?.pre == true
            let start = letters
            for (index, scalar) in text.unicodeScalars.enumerated() {
                if index.isMultiple(of: 8192) { try Task.checkCancellation() }
                if scalar.properties.isWhitespace {
                    bodySpace = true
                    if !pre { separate(32); continue }
                } else {
                    if bodySpace, !body.isEmpty { body.append(" ") }
                    bodySpace = false
                    body.unicodeScalars.append(scalar)
                    if count && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil) { letters += 1 }
                }
                flush()
                output.append(contentsOf: scalar.utf8)
            }
            if letters - start >= 80 {
                for region in active {
                    region.reachedProse = true
                    if region.candidate == nil { region.settled = true }
                }
            }
        }

        private func hidden(_ tag: String, _ attrs: [String: String], role: String, classes: Set<String>) -> Bool {
            if ["head", "nav", "footer", "svg", "template"].contains(tag) || attrs["hidden"] != nil ||
                attrs["aria-hidden"]?.lowercased() == "true" || ["navigation", "contentinfo"].contains(role) { return true }
            if let style = attrs["style"]?.lowercased().filter({ !$0.isWhitespace }),
               style.contains("display:none") || style.contains("visibility:hidden") { return true }
            if !Self.omitted.isDisjoint(with: classes) || Self.omitted.contains(attrs["id"]?.lowercased() ?? "") { return true }
            return news && (tag == "form" || !classes.isDisjoint(with: ["votelinks", "sitebit", "reply"]))
        }

        func begin(_ tag: String, _ attrs: [String: String], parent: Element?) throws -> Element {
            let role = attrs["role"]?.lowercased() ?? ""
            let classes = Set((attrs["class"] ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
            let omit = parent?.hidden == true || hidden(tag, attrs, role: role, classes: classes)
            let href = tag == "a" ? attrs["href"] : nil
            let block = (Self.blocks.contains(tag) && parent?.pre != true)
                || news && !classes.isDisjoint(with: ["comhead", "comment", "subtext"])
            let element = Element(tag, start: output.count, letters: letters, hidden: omit, parent: parent, link: href != nil, block: block)
            guard !omit else { return element }
            if news {
                if classes.contains("comhead") { element.news = "comhead"; byline = false }
                if classes.contains("subtext") { element.news = "subtext"; element.newsPart = true; details = false; pending = nil }
                if parent?.news == "comhead", !classes.isDisjoint(with: ["hnuser", "age"]) {
                    element.news = "byline"
                    if byline { flush(); output.append(contentsOf: " · ".utf8) }
                    byline = true
                }
                if parent?.news == "subtext", tag == "a" || classes.contains("score") {
                    element.newsPart = true
                    element.news = classes.contains("score") ? "score" : "discussion"
                }
            } else {
                if main == nil, tag == "main" || role == "main" {
                    let region = Region(element)
                    main = region
                    active.append(region)
                }
                if article == nil, main == nil || main?.end == 0,
                   tag == "article" || role == "article" || attrs["itemprop"]?.split(whereSeparator: \.isWhitespace).contains("articleBody") == true {
                    let region = Region(element)
                    article = region
                    active.append(region)
                }
                for region in active { region.begin(element, note: role == "note") }
                if tag == "ul" || tag == "ol" { element.list = List() }
            }
            if tag == "br" && element.pre { try write("\n", in: element) }
            else if block && element.news != "subtext" || tag == "br" { separate() }
            if !news, tag == "td" || tag == "th", let parent, parent.tag == "tr" {
                if parent.cells > 0 { pending = nil; output.append(contentsOf: " | ".utf8); bodySpace = true }
                parent.cells += 1
            }
            if let href, parent?.linked != true {
                element.list?.link(attrs["hreflang"]?.lowercased())
                if element.news != "byline" && element.news != "comhead" {
                    element.href = href.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if tag == "img", let alt = attrs["alt"] { try write(alt, in: element, alt: true) }
            return element
        }

        func finish(_ element: Element) {
            guard !element.hidden else { return }
            if element.newsPart, element.news == "discussion" || element.news == "score", element.start < output.count {
                let label = String(decoding: output[element.start...], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if element.news == "discussion" && !label.contains("comment") && label != "discuss" {
                    output.removeSubrange(element.start...)
                    return
                }
                if !details { output.insert(contentsOf: " (".utf8, at: element.start) }
                else { output.insert(contentsOf: ", ".utf8, at: element.start) }
                details = true
            }
            if let raw = element.href, !raw.hasPrefix("#") || raw.hasPrefix("#/") || raw.hasPrefix("#!"), output.count > element.start,
               let url = ResearchHTMLExtraction.destination(raw, base: linkBase ?? base) {
                let target = url.absoluteString
                let label = output[element.start...].drop(while: { $0 == 10 || $0 == 32 })
                if !label.elementsEqual(target.utf8) && !(label.elementsEqual(raw.utf8) && URL(string: raw)?.scheme != nil) {
                    linked += target.utf8.count
                    if linked <= 8_000_000 {
                        output.append(contentsOf: " → ".utf8)
                        output.append(contentsOf: target.utf8)
                    } else { unlinked += 1 }
                }
            }
            if element.newsPart, element.news == "subtext", details { output.append(41); details = false }
            if element.block { separate() }
            for region in active { region.finish(element, letters: letters - element.letters, at: output.count) }
            while let region = active.last, region.root === element {
                active.removeLast()
                region.end = output.count
                if region.trailingLetters == letters { region.lists += region.trailing }
                if region === article {
                    article = nil
                    if region.end > element.start, main == nil || main?.end == 0 {
                        articleLetters += letters - element.letters
                        if let prior = articles.last, prior.end == element.start, region.lists.isEmpty, region.opening.isEmpty {
                            prior.end = region.end
                        } else { articles.append(region) }
                    }
                } else if region.end == element.start { main = nil }
                else { articles.removeAll() }
            }
        }

        func assembled() throws -> (String, [(String, Int)]) {
            if unlinked > 0 { output.append(contentsOf: "\n[\(unlinked) link addresses left out]".utf8) }
            let regions = main.map { [$0] } ?? (articleLetters > 0 && articleLetters * 2 >= letters ? articles : [])
            guard !regions.isEmpty else {
                let text = String(decoding: output, as: UTF8.self)
                return (text, [("source_order", text.count)])
            }
            var inside: [UInt8] = [], links: [UInt8] = [], rest: [UInt8] = []
            func append(_ range: Range<Int>, to bytes: inout [UInt8]) {
                var start = range.lowerBound
                while start < range.upperBound && (output[start] == 10 || output[start] == 32) { start += 1 }
                guard start < range.upperBound else { return }
                if !bytes.isEmpty { bytes.append(10) }
                bytes.append(contentsOf: output[start..<range.upperBound])
            }
            var outside = 0
            for region in regions {
                try Task.checkCancellation()
                var here = region.root.start
                append(outside..<here, to: &rest)
                outside = region.end
                let lists = region.reachedProse ? region.lists : []
                var i = 0
                func copy(until end: Int, to bytes: inout [UInt8]) {
                    while i < lists.count && lists[i].lowerBound < end {
                        let list = lists[i]
                        append(here..<list.lowerBound, to: &bytes)
                        append(list, to: &links)
                        here = list.upperBound
                        i += 1
                    }
                    append(here..<end, to: &bytes)
                    here = end
                }
                if let after = region.after, !region.opening.isEmpty {
                    var held: [UInt8] = []
                    for span in region.opening {
                        copy(until: span.lowerBound, to: &inside)
                        copy(until: span.upperBound, to: &held)
                    }
                    copy(until: after, to: &inside)
                    if !held.isEmpty { inside.append(10); inside += held }
                }
                copy(until: region.end, to: &inside)
            }
            append(outside..<output.count, to: &rest)
            var text = "", order: [(String, Int)] = []
            for (part, bytes) in [("main_region", inside), ("link_lists", links), ("rest_of_page", rest)] where !bytes.isEmpty {
                let segment = String(decoding: bytes, as: UTF8.self)
                if !text.isEmpty { text.append("\n") }
                text += segment
                order.append((part, segment.count))
            }
            return (text, order)
        }
    }
}
