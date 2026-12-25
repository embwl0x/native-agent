import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+PieceFace.swift` | Any piece in Make as one page packet, `page:desk/made:<ref>`, or an earlier version as it was at `page:desk/made:<ref>/<n>`, which the phone draws and the agent reads: a view as it stands with its controls, a table by its rows and cells, a document as it reads with its marks and lines, a whiteboard by its words, each change the same `piece.put` on the same element; a file by what it is; why it exists and what became of it; and `page:desk/made`, everything in Make, newest first |

extension NativeAgentEngine {
    private static let listed = 200
    private static let columnsListed = 40

    @concurrent func offeredPiece(_ item: String) async throws -> Bool {
        if item == PageFaceKey.madeList { return true }
        guard let ref = PageFaceKey.madeRef(item) else { return false }
        let versions = try MakeStudio.isRef(ref) ? MakeStudio(dataRoot: dataRoot).readMeta(ref)?.versions ?? [] : []
        return !versions.isEmpty
    }

    @concurrent func madeFace(_ item: String) async throws -> (face: PartFace, sources: [String: [String]])? {
        if item == PageFaceKey.madeList { return (await madeListFace(), [:]) }
        guard let ref = PageFaceKey.madeRef(item) else { return nil }
        let studio = MakeStudio(dataRoot: dataRoot)
        guard MakeStudio.isRef(ref), let meta = try studio.readMeta(ref), let newest = meta.versions.last else {
            throw PartCallError(code: "item_unavailable", message: "It is no longer in Make.")
        }
        if let asked = PageFaceKey.madeVersion(item), asked != newest.n { return (try Self.earlier(asked, of: meta, in: studio), [:]) }
        let (name, type) = studio.described(meta, newest)
        var sections: [PartFace.Section] = [], fault: String?
        do {
            if type == BoardDocument.viewType { sections = try await viewSections(ref) }
            else {
                sections = [Self.whole(meta, type: type, version: newest)]
                if let held = try studio.holdingParts(meta) {
                    if SheetTable.delimiter(type: type) == nil, !BoardDocument.isBoard(type: type), type != Reel.type {
                        let read = try DeskPieceShelf.words(studio.checkedFile(ref, newest))
                        sections.append(.init(id: "reads", footer: read.cut ? "The rest is in the whole file." : nil, rows: [],
                            block: .init(key: "reads", text: NativeAgentSecretRedactor.redactText(read.text), format: type.hasPrefix("m") ? "markdown" : "plain", copy: true)))
                    }
                    sections += Self.parts(held, of: ref, type: type)
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { fault = error.localizedDescription }
        sections.append(Self.past(meta, type: type, landed: studio.landedWords(meta), fault: fault))
        let sources = newest.peerID.map { peer in Dictionary(sections.map { ($0.id, ["peer:" + peer]) }) { first, _ in first } } ?? [:]
        return (PartFace(title: name, sections: sections), sources)
    }

    private static func earlier(_ number: Int, of meta: MakeStudio.Meta, in studio: MakeStudio) throws -> PartFace {
        guard let version = meta.made(number) else {
            throw PartCallError(code: "item_unavailable", message: "Version \(number) is no longer in Make.")
        }
        let (name, type) = studio.described(meta, version)
        var sections = [whole(meta, type: type, version: version)]
        let row = PartFace.Row(id: "piece-latest", title: "This is version \(number). The latest is \(meta.versions.last?.n ?? number).",
                               at: stamp(version.created), open: PageFaceKey.madeLink(meta.ref))
        sections.append(.init(id: "piece-version", style: .list, rows: [row]))
        return PartFace(title: name, sections: sections)
    }

    private func madeListFace() async -> PartFace {
        let shelf = await MainActor.run { [make] in
            make.start()
            let metas = make.allMetadata.filter { $0.ref != MakeStudio.tableRef && !$0.versions.isEmpty }
                .sorted { ($0.versions.last?.created ?? "") > ($1.versions.last?.created ?? "") }
            let rows = metas.prefix(Self.listed).compactMap { meta in
                meta.versions.last.map { newest in
                    (meta, newest, MakeStudio.name(meta) { make.measure(meta.ref, $0) }, make.measure(meta.ref, newest).type)
                }
            }
            return (rows: rows, count: metas.count, loaded: make.loaded, fault: make.fault ?? MakeShelfFace.unread(make.incomplete.count))
        }
        var rows = shelf.rows.map { meta, newest, name, type in
            PartFace.Row(id: PageFaceKey.made(meta.ref), title: name, detail: Self.kind(type, versions: meta.versions.count), at: Self.stamp(newest.created),
                         open: PageFaceKey.madeLink(meta.ref))
        }
        if let fault = shelf.fault { rows.insert(.init(id: "made-unread", title: fault, tone: .attention), at: 0) }
        else if !shelf.loaded { rows = [.init(id: "made-reading", title: "Reading Make\u{2026}", tone: .quiet)] }
        else if rows.isEmpty { rows = [.init(id: "made-none", title: "Nothing is in Make yet.", tone: .quiet)] }
        let more = shelf.count > Self.listed ? "The newest \(Self.listed) of \(shelf.count). The rest are in Make on your Mac." : nil
        return PartFace(title: "What I made", sections: [.init(id: "made-list", style: .list, footer: more, rows: rows)])
    }

    private func viewSections(_ ref: String) async throws -> [PartFace.Section] {
        let stands = try await panes.standingFace(ref)
        let marks = Set(stands.parts.filter { $0.type == "mark" }.map(\.id))
        func live(_ row: PartFace.Row) -> PartFace.Row {
            var row = row
            row.rows = row.rows?.map(live)
            guard let own = stands.rows[row.id], var control = own.control else { return row }
            control.call = Self.put(ref, row.id, marks.contains(row.id) ? [:] : ["type": .string("setting")])
            (row.control, row.value) = (control, own.value)
            return row
        }
        var sections = stands.face.sections.map { section in
            var section = section
            section.rows = section.rows.map(live)
            return section
        }
        let lines = stands.parts.compactMap { part -> PartFace.Row? in
            switch part.type {
            case "row":
                return part.fields["value"].flatMap(ConversationPanes.said).flatMap {
                    Self.line(part.id, title: part.string("title") ?? part.string("text") ?? part.id, words: $0, in: ref)
                }
            case "paragraph": return part.string("text").flatMap { Self.line(part.id, title: "Words", words: $0, in: ref) }
            default: return nil
            }
        }
        if !lines.isEmpty { sections.append(Self.capped("change", title: "Change a line", rows: lines, folded: true)) }
        return sections
    }

    private static func parts(_ held: BoardDocument, of ref: String, type: String) -> [PartFace.Section] {
        if SheetTable.delimiter(type: type) != nil { return sheet(held.elements, of: ref) }
        if BoardDocument.isBoard(type: type) {
            let rows = held.elements.compactMap { element in
                element.string("text").flatMap { line(element.id, title: element.type.prefix(1).uppercased() + element.type.dropFirst(), words: $0, in: ref) }
            }
            return rows.isEmpty ? [] : [capped("words", title: "What it says", rows: rows)]
        }
        var sections: [PartFace.Section] = []
        let marks = held.elements.filter { $0.type == "mark" }.map { mark in
            PartFace.Row(id: mark.id, title: NativeAgentSecretRedactor.redactText(mark.string("text") ?? mark.id),
                         control: .toggle(mark.fields["crossed"] == .bool(true), call: put(ref, mark.id)))
        }
        if !marks.isEmpty { sections.append(capped("marks", title: "Its list", rows: marks)) }
        let lines = held.elements.compactMap { part in
            part.string("text").flatMap { line(part.id, title: part.type == "mark" ? "On its list" : "Words", words: $0, in: ref) }
        }
        if !lines.isEmpty { sections.append(capped("change", title: "Change its words", rows: lines, folded: true)) }
        return sections
    }

    private static func sheet(_ rows: [BoardDocument.Element], of ref: String) -> [PartFace.Section] {
        func cells(_ element: BoardDocument.Element) -> [String] { element.fields["cells"]?.items?.map { $0.stringValue ?? "" } ?? [] }
        let headings = rows.first.map(cells) ?? []
        func heading(_ column: Int) -> String {
            headings.indices.contains(column) && !headings[column].isEmpty ? headings[column] : SheetTable.letters(column)
        }
        let widest = max(headings.count, rows.dropFirst().prefix(listed).map { $0.fields["cells"]?.items?.count ?? 0 }.max() ?? 0)
        let drawn = rows.dropFirst().prefix(listed).enumerated().map { index, element in
            let held = Array(cells(element).prefix(columnsListed)), columns = min(max(held.count, headings.count), columnsListed)
            let rest = held.enumerated().dropFirst().filter { !$0.element.isEmpty }.map { heading($0.offset) + " " + $0.element }
            return PartFace.Row(id: element.id, title: held.first.flatMap { $0.isEmpty ? nil : PartFace.oneLine(NativeAgentSecretRedactor.redactText($0), limit: 160) } ?? "Row \(index + 2)",
                detail: rest.isEmpty ? nil : PartFace.oneLine(NativeAgentSecretRedactor.redactText(rest.joined(separator: " \u{00B7} ")), limit: 240),
                rows: (0..<columns).map { column in
                    let words = column < held.count ? held[column] : ""
                    return line(element.id, column: SheetTable.letters(column), title: heading(column), words: words, in: ref)
                        ?? .init(id: "change:" + element.id + ":" + SheetTable.letters(column), title: heading(column), value: "Held back here")
                })
        }
        return drawn.isEmpty ? [] : [capped("rows", title: "Its rows", rows: drawn, of: rows.count - 1, columns: widest)]
    }

    private static func line(_ id: String, column: String? = nil, title: String, words: String, in ref: String) -> PartFace.Row? {
        guard NativeAgentSecretRedactor.redactText(words) == words else { return nil }
        return PartFace.Row(id: "change:" + id + (column.map { ":" + $0 } ?? ""), title: title,
                            control: .field(words, call: put(ref, id, column.map { ["column": .string($0)] } ?? [:])))
    }

    private static func put(_ ref: String, _ id: String, _ fields: [String: PartFace.Value] = [:]) -> PartFace.Call {
        PartFace.Call("piece.put", fields.merging(["ref": .string(ref), "id": .string(id)]) { $1 })
    }

    private static func capped(_ id: String, title: String, rows: [PartFace.Row], of count: Int? = nil, columns: Int = 0,
                               folded: Bool? = nil) -> PartFace.Section {
        let count = count ?? rows.count
        let first = [count > listed ? "\(listed) of \(count)" : nil, columns > columnsListed ? "\(columnsListed) of \(columns) columns" : nil].compactMap { $0 }
        return .init(id: id, title: title, style: .list,
                     footer: first.isEmpty ? nil : "The first " + first.joined(separator: ", ") + ". The rest are in the whole file.",
                     rows: Array(rows.prefix(listed)), folded: folded)
    }

    private static func whole(_ meta: MakeStudio.Meta, type: String, version: MakeStudio.Version) -> PartFace.Section {
        let ref = meta.ref, key = "piece:" + ref
        return .init(id: key, rows: [], block: .init(kind: "leaf", key: key, revision: String(version.n),
            leaf: BoardDocument.isBoard(type: type) ? BoardDocument.type : "preview", ref: ref, alt: "A " + MakeStudio.kindWord(type: type).lowercased() + " I made, " + standing(version.n, of: meta) + "."))
    }

    private static func past(_ meta: MakeStudio.Meta, type: String, landed: String, fault: String?) -> PartFace.Section {
        var rows: [PartFace.Row] = []
        if let fault { rows.append(.init(id: "piece-fault", title: "I couldn't read what it holds: " + fault, tone: .attention)) }
        rows.append(.init(id: "piece-kind", title: MakeStudio.kindWord(type: type) + " \u{00B7} " + (meta.versions.last.map { standing($0.n, of: meta) } ?? count(0)), at: meta.versions.last.flatMap { stamp($0.created) }))
        if let words = meta.reason?.words, !words.isEmpty { rows.append(.init(id: "piece-for", title: "Made for", detail: words)) }
        if let item = meta.reason?.item { rows.append(.init(id: "piece-item", title: "The work it belongs to", open: "page:desk/" + item)) }
        rows.append(.init(id: "piece-landed", title: "What became of it", detail: landed.prefix(1).uppercased() + landed.dropFirst() + "."))
        return .init(id: "piece-past", title: "About it", style: .values, rows: rows, folded: fault == nil)
    }

    private static func standing(_ number: Int, of meta: MakeStudio.Meta) -> String {
        guard meta.versions.count > 1 || meta.versions.last?.n != number else { return "one version" }
        return "version \(number)" + (meta.versions.last?.n == number ? ", the newest of \(meta.versions.count)" : "")
    }
    private static func count(_ versions: Int) -> String { versions == 1 ? "one version" : "\(versions) versions" }
    private static func kind(_ type: String, versions: Int) -> String { MakeStudio.kindWord(type: type) + " \u{00B7} " + count(versions) }
    private static func stamp(_ created: String) -> String? { NativeTimestampFormat.parseISO8601(created).map(NativeTimestampFormat.fractionalZulu) }
}
