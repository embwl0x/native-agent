import Foundation
// Blueprint: | `PartFace+About.swift` | What a thing on a face is about: the short name (`about`) a mark, row, block, chart series or data point, table row, timeline event or link in its words carries, everything sharing one standing out together when the user points at any of them; a face's words with such a link (`[the spike](about:spike)`) made plain at admission, each named run kept beside them (`Named`), so no reader downstream meets a link; every name a face draws and how often, the documents whose names are known only once they are read (`unread`); and the rows its marks alone show, a hidden row's own children standing in its place |

extension PartFace {
    public enum About {
        public static let action = "pane.point"
        public static let limit = 40
        public static let scheme = "about"
        static let opening = "](" + scheme + ":"

        public static func name(_ given: String) -> String? {
            let name = (given.removingPercentEncoding ?? given).trimmingCharacters(in: .whitespaces)
            return name.isEmpty || name.count > limit || name.contains(where: { $0.isNewline || $0 == "(" || $0 == ")" }) ? nil : name
        }

        public static func name(of url: URL) -> String? {
            guard url.scheme?.lowercased() == scheme else { return nil }
            return name(String(url.absoluteString.dropFirst(scheme.count + 1)))
        }

        public static func call(_ name: String?, shown: String?) -> Call {
            var args: [String: Value] = [:]
            if let name { args["about"] = .string(name) }
            if let shown { args["shown"] = .string(shown) }
            return Call(action, args)
        }
    }

    public func naming() -> PartFace {
        func plain(_ text: String?, _ field: String, _ named: inout [Named]) -> String? {
            text.map { $0.contains(About.opening) ? Named.plain($0, field, into: &named) : $0 }
        }
        func plainRow(_ given: Row) -> Row {
            var named: [Named] = []
            var row = given
            row.title = plain(given.title, "title", &named) ?? ""
            row.detail = plain(given.detail, "detail", &named)
            row.value = plain(given.value, "value", &named)
            if !named.isEmpty { row.named = named }
            row.rows = given.rows?.map(plainRow)
            return row
        }
        var named: [Named] = []
        let title = plain(self.title, "title", &named), line = plain(self.line, "line", &named)
        var face = PartFace(title: title, line: line, tone: tone, sections: sections.map { given in
            var named: [Named] = []
            var section = given
            section.title = plain(given.title, "title", &named)
            section.footer = plain(given.footer, "footer", &named)
            if !named.isEmpty { section.named = named }
            section.rows = given.rows.map(plainRow)
            section.block = given.block?.naming()
            return section
        }, detail: detail, opened: opened, columns: columns)
        face.named = named.isEmpty ? self.named : named
        return face
    }

    public var abouts: [String: Int] {
        var held: [String: Int] = [:]
        func add(_ name: String?) { if let name { held[name, default: 0] += 1 } }
        func addWords(_ named: [Named]?) { for entry in named ?? [] { add(entry.about) } }
        addWords(named)
        for section in sections {
            addWords(section.named)
            for row in section.allRows {
                add(row.about)
                addWords(row.named)
            }
            guard let block = section.block else { continue }
            add(block.about)
            if block.kind == "document", block.format == "markdown", let text = block.text { for name in Named.names(in: text) { add(name) } }
            for item in block.canvas?.flat ?? [] {
                add(item.about)
                addWords(item.named)
            }
            for series in block.chart?.series ?? [] { for name in series.abouts { add(name) } }
            for reference in block.chart?.references ?? [] { add(reference.about) }
            for row in block.table?.rows ?? [] {
                add(row.about)
                addWords(row.named)
            }
            for event in block.timeline?.events ?? [] {
                add(event.about)
                addWords(event.named)
            }
        }
        return held
    }

    public func bare(line: String?) -> PartFace {
        var face = PartFace(line: line, tone: tone, sections: sections, detail: detail, columns: columns)
        face.named = named?.filter { $0.field == "line" }
        return face
    }

    public func holds(about name: String) -> Bool { !unread.isEmpty || abouts[name] != nil }

    var unread: [Block] {
        sections.compactMap(\.block).filter { $0.kind == "document" && $0.format == "markdown" && $0.text == nil }
    }

    var showing: PartFace {
        guard sections.contains(where: { $0.containsRow { $0.onlyMarks == true } }) else { return self }
        func kept(_ rows: [Row]) -> [Row] {
            rows.flatMap { given -> [Row] in
                var row = given
                row.rows = given.rows.map(kept)
                return given.onlyMarks == true ? row.rows ?? [] : [row]
            }
        }
        var face = self
        face.sections = sections.compactMap { given in
            var section = given
            section.rows = kept(given.rows)
            return section.block == nil && section.rows.isEmpty && !given.rows.isEmpty ? nil : section
        }
        return face
    }
}

extension PartFace.Block {
    func naming() -> Self {
        func plain(_ text: inout String?, _ named: inout [PartFace.Named]?, _ field: String) {
            guard let given = text, given.contains(PartFace.About.opening) else { return }
            var found: [PartFace.Named] = []
            text = PartFace.Named.plain(given, field, into: &found)
            named = found.isEmpty ? nil : found
        }
        var block = self
        block.table?.rows = table?.rows?.map { given in
            var row = given
            plain(&row.label, &row.named, "label")
            return row
        }
        block.timeline?.events = timeline?.events?.map { given in
            var event = given
            plain(&event.words, &event.named, "words")
            return event
        }
        if let canvas, canvas.containsItem(where: { $0.text?.contains(PartFace.About.opening) == true }) {
            block.canvas = canvas.mapping { given in
                var item = given
                plain(&item.text, &item.named, "text")
                return item
            }
        }
        return block
    }
}
