import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Contents.swift` | What a piece holds, part by part: a board's and a view's own elements, a table's rows and a document's paragraphs and marks, each with an id that stays with it from version to version and the hand that last changed it, written back so nothing else in the file moves |

extension MakeStudio {
    struct Stamp: Codable, Sendable, Equatable {
        var id: String
        var by: String?
        var changedBy: String?
    }

    struct Stamps: Codable, Sendable, Equatable {
        var version: Int
        var parts: [Stamp]
    }

    enum Form: Equatable {
        case elements
        case rows(Unicode.Scalar)
        case words

        init?(type: String) {
            if BoardDocument.holdsElements(type: type) { self = .elements }
            else if let delimiter = SheetTable.delimiter(type: type) { self = .rows(delimiter) }
            else if ["md", "markdown", "txt", "text"].contains(type) { self = .words }
            else { return nil }
        }
    }

    struct Written {
        let text: String
        var stamps: [Stamp]?
        var keys: [String] = []
    }

    struct Contents {
        var document: BoardDocument
        private let form: Form
        private let sheet: SheetTable
        private let blocks: PieceWords
        private let places: [String: Int]

        init(_ text: String, form: Form, stamps: ([String]) -> [Stamp]) throws {
            self.form = form
            var sheet = SheetTable("", delimiter: ","), blocks = PieceWords("")
            var given: [BoardDocument.Element] = []
            switch form {
            case .elements:
                document = try BoardDocument(text)
                (self.sheet, self.blocks, places) = (sheet, blocks, [:])
                return
            case .rows(let delimiter):
                sheet = SheetTable(text, delimiter: delimiter)
                given = sheet.rows.enumerated().map { index, row in
                    var fields: [String: PartFace.Value] = ["type": .string("row"), "cells": .array(row.fields.map { .string($0.value) })]
                    if index == 0 { fields["heading"] = .bool(true) }
                    return .init(fields)
                }
            case .words:
                blocks = PieceWords(text)
                given = blocks.parts.map(\.element)
            }
            let marks = stamps(Self.keys(sheet, blocks, form: form))
            for (index, stamp) in marks.enumerated() where given.indices.contains(index) {
                given[index].fields["id"] = .string(stamp.id)
                given[index].fields["by"] = stamp.by.map(PartFace.Value.string)
                given[index].fields["changedBy"] = stamp.changedBy.map(PartFace.Value.string)
            }
            document = BoardDocument(elements: given)
            (self.sheet, self.blocks) = (sheet, blocks)
            places = Dictionary(given.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        }

        private static func keys(_ sheet: SheetTable, _ blocks: PieceWords, form: Form) -> [String] {
            form == .words ? blocks.parts.map(\.text) : sheet.rows.map { $0.fields.map(\.value).joined(separator: "\u{1F}") }
        }

        static func keys(_ text: String, form: Form) -> [String] {
            switch form {
            case .elements: []
            case .rows(let delimiter): keys(SheetTable(text, delimiter: delimiter), PieceWords(""), form: form)
            case .words: keys(SheetTable("", delimiter: ","), PieceWords(text), form: form)
            }
        }

        private var stamps: [Stamp] {
            document.elements.map { Stamp(id: $0.id, by: $0.string("by"), changedBy: $0.string("changedBy")) }
        }

        mutating func written(by hand: String) throws -> Written {
            switch form {
            case .elements: return Written(text: document.text, stamps: nil)
            case .rows:
                var next = sheet
                next.rows = []
                for element in document.elements {
                    let cells = element.fields["cells"]?.items?.map { $0.stringValue ?? "" } ?? []
                    if let place = places[element.id] { next.rows.append(sheet.rows[place]) } else { next.addRow() }
                    let row = next.rows.count - 1
                    if row < document.elements.count - 1, next.rows[row].end.isEmpty { next.rows[row].end = next.lineEnd }
                    for (column, value) in cells.enumerated() where !next.rows[row].fields.indices.contains(column)
                        || next.rows[row].fields[column].value != value { next.set(row: row, column: column, to: value) }
                }
                return Written(text: next.text, stamps: stamps, keys: Self.keys(next, blocks, form: form))
            case .words:
                var parts: [PieceWords.Part] = [], prior: Int?
                for element in document.elements {
                    let place = places[element.id], stands = place.map { blocks.parts[$0] }
                    let part: PieceWords.Part
                    if let stands {
                        let was = stands.element
                        let same = was.fields["text"] == element.fields["text"] && was.fields["crossed"] == element.fields["crossed"]
                            && was.type == element.type
                        part = same ? stands : stands.rewritten(as: element)
                    } else { part = PieceWords.Part(element: element) }
                    if let last = parts.indices.last, place == nil || prior != place.map({ $0 - 1 }) { parts[last].leave(roomFor: part) }
                    parts.append(part)
                    prior = place
                }
                let text = PieceWords(lead: blocks.lead, parts: parts).text
                let parsed = PieceWords(text)
                var elements: [BoardDocument.Element] = []
                var offset = parsed.lead.utf8.count, boundary = blocks.lead.utf8.count
                for (source, part) in zip(document.elements, parts) {
                    boundary += part.text.utf8.count + part.end.utf8.count
                    guard offset < boundary else {
                        throw Refusal(reason: "merged_parts", message: "That edit would absorb another part. Separate the paragraphs or close the code block. Nothing changed.")
                    }
                    var first = true
                    while offset < boundary, parsed.parts.indices.contains(elements.count) {
                        let next = parsed.parts[elements.count]
                        var element = next.element
                        if first {
                            for key in ["id", "by", "changedBy"] { element.fields[key] = source.fields[key] }
                        } else {
                            element.fields["id"] = .string(BoardDocument.mintID())
                            element.fields["by"] = .string(hand)
                        }
                        elements.append(element)
                        first = false
                        offset += next.text.utf8.count + next.end.utf8.count
                    }
                }
                document.elements = elements
                return Written(text: text, stamps: stamps)
            }
        }
    }

    static func hand(of version: Version) -> String { version.hand ?? (version.personEditOf != nil ? "owner" : version.madeBy ?? "agent") }

    func words(_ ref: String, _ version: Version, form: Form) throws -> String {
        let file = try checkedFile(ref, version), limit = form == .elements ? MakePreviewFace.wordsLimit : SheetTable.readLimit
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= limit else {
            throw Refusal(reason: "board_too_large", message: "This piece is over \(limit / 1_000_000) MB, more than its parts can be read at.")
        }
        return try String(contentsOf: file, encoding: .utf8)
    }

    func form(_ ref: String, _ version: Version) -> Form? { Form(type: Self.fileType(url(ref, version))) }

    func contents(_ meta: Meta, _ version: Version) throws -> Contents {
        let type = Self.fileType(url(meta.ref, version))
        guard let form = Form(type: type) else {
            throw Refusal(reason: "no_parts", message: """
                \(name(meta)) is a \(Self.kindWord(type: type).lowercased()), which has no parts to change one by one. \
                make.add lays a whole new version over it.
                """)
        }
        return try contents(meta, version, form: form)
    }

    func contents(_ meta: Meta, _ version: Version, form: Form) throws -> Contents {
        let text = try words(meta.ref, version, form: form)
        var contents = try Contents(text, form: form) { stamps(meta, version, keys: $0, form: form) }
        if form == .elements { contents.document = standing(contents.document, on: meta.ref, version) }
        return contents
    }

    public func holding(_ ref: String) throws -> (meta: Meta, version: Version, document: BoardDocument)? {
        guard let meta = try readMeta(ref), let newest = meta.versions.last else { return nil }
        return (meta, newest, try contents(meta, newest).document)
    }

    package func holdingParts(_ meta: Meta) throws -> BoardDocument? {
        guard let newest = meta.versions.last, let form = form(meta.ref, newest) else { return nil }
        return try contents(meta, newest, form: form).document
    }

    func stampsFile(_ ref: String, _ version: Version) -> URL { folder(ref).appendingPathComponent("v\(version.n).parts.json") }

    private func savedStamps(_ file: URL) -> Stamps? {
        guard let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Stamps.self, from: data),
              Set(kept.parts.map(\.id)).count == kept.parts.count else { return nil }
        return kept
    }

    private func stamps(_ meta: Meta, _ version: Version, keys: [String], form: Form) -> [Stamp] {
        let made = Self.hand(of: version)
        func fresh() -> [Stamp] { keys.indices.map { Stamp(id: "p\(version.n)-\($0 + 1)", by: made) } }
        if let own = savedStamps(stampsFile(meta.ref, version)) { return own.parts.count == keys.count ? own.parts : fresh() }
        guard let kept = savedStamps(folder(meta.ref).appendingPathComponent("parts.json")) else { return fresh() }
        if kept.version == version.n { return kept.parts.count == keys.count ? kept.parts : fresh() }
        guard kept.version < version.n, let earlier = meta.versions.first(where: { $0.n == kept.version }),
              self.form(meta.ref, earlier) == form, let text = try? words(meta.ref, earlier, form: form) else { return fresh() }
        let before = Contents.keys(text, form: form)
        guard before.count == kept.parts.count else { return fresh() }
        return Self.following(kept.parts, was: before, now: keys, in: version.n, by: made)
    }

    private func keep(_ stamps: [Stamp], of version: Version, in ref: String) throws {
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(Stamps(version: version.n, parts: stamps)), to: stampsFile(ref, version))
    }

    func keep(_ written: Written, _ stamps: [Stamp], of version: Version, in meta: Meta) throws {
        guard let form = form(meta.ref, version) else { return }
        if form == .words { return try keep(stamps, of: version, in: meta.ref) }
        let now = Contents.keys(written.text, form: form)
        try keep(now == written.keys ? stamps : Self.following(stamps, was: written.keys, now: now, in: version.n, by: Self.hand(of: version)),
                 of: version, in: meta.ref)
    }

    func followParts(_ meta: Meta, from before: Version?, to version: Version) throws {
        guard let before, let form = form(meta.ref, version), form != .elements, self.form(meta.ref, before) == form,
              let text = try? words(meta.ref, before, form: form), let next = try? words(meta.ref, version, form: form) else { return }
        let was = Contents.keys(text, form: form), now = Contents.keys(next, form: form)
        let stood = stamps(meta, before, keys: was, form: form)
        try keep(Self.following(stood, was: was, now: now, in: version.n, by: Self.hand(of: version)), of: version, in: meta.ref)
    }

    static func following(_ stamps: [Stamp], was: [String], now: [String], in version: Int, by hand: String) -> [Stamp] {
        var from = [Int?](repeating: nil, count: now.count), taken = [Bool](repeating: false, count: was.count)
        func same(_ old: Int, _ new: Int) -> Bool {
            guard was.indices.contains(old), now.indices.contains(new), from[new] == nil, !taken[old], was[old] == now[new] else { return false }
            (from[new], taken[old]) = (old, true)
            return true
        }
        var head = 0
        while same(head, head) { head += 1 }
        var tail = 1
        while same(was.count - tail, now.count - tail) { tail += 1 }
        func once(_ words: [String], free: (Int) -> Bool) -> [String: Int] {
            Dictionary(words.indices.filter(free).map { (words[$0], $0) }, uniquingKeysWith: { _, _ in -1 }).filter { $0.value >= 0 }
        }
        let olds = once(was) { !taken[$0] }
        for (words, new) in once(now, free: { from[$0] == nil }) { if let old = olds[words] { _ = same(old, new) } }
        for new in now.indices.dropFirst() { if let old = from[new - 1] { _ = same(old + 1, new) } }
        for new in now.indices.dropLast().reversed() { if let old = from[new + 1] { _ = same(old - 1, new) } }
        var changed: [Int: Int] = [:]
        for new in now.indices where from[new] == nil {
            guard let before = new == 0 ? -1 : from[new - 1], let after = new == now.count - 1 ? was.count : from[new + 1],
                  after - before == 2, !taken[before + 1], reworded(was[before + 1], now[new]) else { continue }
            changed[new] = before + 1
        }
        return now.indices.map { new in
            if let old = from[new] { return stamps[old] }
            guard let old = changed[new] else { return Stamp(id: "p\(version)-\(new + 1)", by: hand) }
            var stamp = stamps[old]
            stamp.changedBy = hand
            return stamp
        }
    }

    private static func reworded(_ old: String, _ new: String) -> Bool {
        let a = old.count, b = new.count
        var matched = 0
        for (left, right) in zip(old, new) {
            guard left == right else { break }
            matched += 1
        }
        for (left, right) in zip(old.reversed(), new.reversed()) {
            guard matched < min(a, b), left == right else { break }
            matched += 1
        }
        return matched * 2 >= max(a, b)
    }
}
