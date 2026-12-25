import CoreGraphics
import Foundation
// Blueprint: | `FaceDrawing.swift` | `FaceDrawing`: a page's drawing, held by the page's sessions across visits: a row whose act the user is still waiting on, or has just heard is done, stays where it stood though it has left the page (`keep`), unless the same row stands elsewhere on it (`left`), and each section as it was last drawn (`FaceDrawn`, one value kept while nothing it is made of changed, so its view is skipped), and in a section that changed only the changed top-level rows drawn for this door again; one pass over a changed section gives its lines in order (`FaceLine`), the rows the keyboard walks, its controls, the rows whose items are read, its document and what Find matched; Find, the page's or the chat's, opens the folds that lead to a match without touching the user's own, and the page's leaves out the rows with none, what is matched, drawn and read all from the same lines, a page's tools (`tools`) left as they are; a list is cut to eight with a More line only where a conversation or the phone draws it (`FacePageSession.cutsRows`); each trailing control's measured width, let go when its row no longer holds one; and the width its pages last measured (`FaceColumn`) |

struct FaceLine: Equatable, Identifiable, Sendable {
    let id: FaceItemID
    let row: PartFace.Row
    let depth: Int
    let found: Bool
}

final class FaceDrawn: Identifiable, Equatable, Sendable {
    let section: PartFace.Section
    let source: PartFace.Section?
    let open: Bool
    let lines: [FaceLine]
    let hidden: Int
    let matches: [FaceItemID]
    let demanded: [PartFace.Row]
    let finds: String
    var id: String { section.id }
    var usesLeaf: Bool { section.block?.kind == "leaf" || section.block?.kind == "view" || !demanded.isEmpty }
    var order: [FaceItemID] { section.block == nil ? lines.map(\.id) : [] }
    var controls: [FaceItemID] { section.block == nil ? lines.filter { $0.row.control != nil }.map(\.id) : [] }
    var document: PartFace.Block? {
        guard open, let block = section.block, block.kind == "document", block.text == nil else { return nil }
        return block
    }
    var stands: [FaceItemID] { section.block.map { [FaceItemID(section: section.id, row: $0.key, block: true)] } ?? order }

    init(section: PartFace.Section, source: PartFace.Section?, open: Bool, lines: [FaceLine], hidden: Int, matches: [FaceItemID],
         demanded: [PartFace.Row], finds: String) {
        self.section = section; self.source = source; self.open = open; self.lines = lines; self.hidden = hidden
        self.matches = matches; self.demanded = demanded; self.finds = finds
    }

    static func == (lhs: FaceDrawn, rhs: FaceDrawn) -> Bool { lhs === rhs }
}

@MainActor final class FaceColumn {
    var width: CGFloat = 0
}

@MainActor final class FaceDrawing {
    struct Reading: Equatable {
        var folds: Set<FaceFold>
        let query: String
        let keeping: [FaceItemID]?
        let found: String?
    }

    private final class Held {
        let live: PartFace.Section
        let shown: PartFace.Section?
        let rows: [PartFace.Row]
        let source: PartFace.Section?
        let reading: Reading
        let drawn: FaceDrawn?

        init(live: PartFace.Section, shown: PartFace.Section?, rows: [PartFace.Row], source: PartFace.Section?, reading: Reading, drawn: FaceDrawn?) {
            (self.live, self.shown, self.rows) = (live, shown, rows)
            (self.source, self.reading, self.drawn) = (source, reading, drawn)
        }
    }

    private struct Laid {
        var section: PartFace.Section
        let source: PartFace.Section?
    }

    static let foldAfter = 8
    let column: FaceColumn
    var controlWidths: [String: CGFloat] = [:]
    private var held: [String: [String: Held]] = [:]
    private(set) var departed: Set<FaceItemID> = []
    private(set) var left: Set<FaceItemID> = []

    init(column: FaceColumn = FaceColumn()) { self.column = column }

    static func measures(_ row: PartFace.Row) -> Bool { row.control != nil || row.group.contains { $0.control != nil } }

    func drawn(_ sections: [PartFace.Section], scope: String, shelf: String, staying: Set<FaceItemID>, among last: inout [String: [PartFace.Section]],
               live: (PartFace.Section) -> PartFace.Section,
               picks: (PartFace.Section) -> ((PartFace.Row) -> Bool)?, reading: (PartFace.Section) -> Reading) -> [FaceDrawn] {
        let before = held[shelf] ?? [:]
        var now: [String: Held] = [:]
        var shown: [Laid] = sections.map { $0.more == nil ? Laid(section: $0, source: nil) : Laid(section: live($0), source: $0) }
        if staying.isEmpty { (departed, left) = ([], []) } else { departed.formUnion(keep(staying, from: last[scope] ?? [], in: &shown, scope: scope)) }
        last[scope] = shown.map(\.section)
        for laid in shown {
            let id = FaceView.drawnID(laid.section, scope: scope)
            now[id] = draw(laid.section, paged: laid.source, id: id, picks: picks(laid.section), reading: reading(laid.section), was: before[id])
        }
        for (id, old) in before where now[id] == nil { forget(old.shown?.rows ?? [], keeping: [], in: id) }
        held[shelf] = now
        return shown.compactMap { now[FaceView.drawnID($0.section, scope: scope)]?.drawn }
    }

    private func keep(_ staying: Set<FaceItemID>, from old: [PartFace.Section], in shown: inout [Laid], scope: String) -> Set<FaceItemID> {
        func items(_ section: PartFace.Section) -> [(item: FaceItemID, row: PartFace.Row)] {
            let id = FaceView.drawnID(section, scope: scope)
            return section.allRows.map { (FaceItemID(section: id, row: $0.id), $0) }
        }
        let here = shown.flatMap { items($0.section) }, stands = Set(here.map { $0.item }), homes = Dictionary(grouping: here) { $0.row.id }
        left.subtract(stands)
        for (item, row) in old.flatMap(items) where staying.contains(item) && !stands.contains(item) {
            if homes[row.id]?.contains(where: { $0.row.same(as: row) }) == true { left.insert(item) }
        }
        var kept: Set<FaceItemID> = []
        for (place, was) in old.enumerated() {
            for (index, row) in was.rows.enumerated() {
                let item = FaceItemID(section: FaceView.drawnID(was, scope: scope), row: row.id)
                guard staying.contains(item), !stands.contains(item), !left.contains(item) else { continue }
                kept.insert(item)
                if let at = shown.firstIndex(where: { $0.section.id == was.id }) {
                    let above = Set(was.rows[..<index].map(\.id))
                    let spot = shown[at].section.rows.lastIndex { above.contains($0.id) }.map { $0 + 1 } ?? 0
                    shown[at].section.rows.insert(row, at: spot)
                } else {
                    var alone = was
                    alone.rows = [row]
                    alone.more = nil
                    shown.insert(Laid(section: alone, source: nil), at: min(place, shown.count))
                }
            }
        }
        return kept
    }

    private func draw(_ live: PartFace.Section, paged source: PartFace.Section?, id: String, picks: ((PartFace.Row) -> Bool)?,
                      reading: Reading, was: Held?) -> Held {
        var reading = reading
        reading.folds = reading.folds.filter { $0.section == id }
        let same = was?.live == live
        let shown = same ? was?.shown : shown(live, id: id, was: was)
        let rows = picks.map { (shown?.rows ?? []).filter($0) } ?? shown?.rows ?? []
        if let was, same || was.shown == shown, was.rows == rows, was.source == source, was.reading == reading {
            if same { return was }
            return Held(live: live, shown: was.shown, rows: was.rows, source: was.source, reading: reading, drawn: was.drawn)
        }
        var section = shown
        section?.rows = rows
        let drawn = section.flatMap { Self.lay($0, source: source, reading: reading) }
        return Held(live: live, shown: shown, rows: rows, source: source, reading: reading, drawn: drawn)
    }

    private func shown(_ live: PartFace.Section, id: String, was: Held?) -> PartFace.Section? {
        var drawn: PartFace.Section
        if let was, !was.live.rows.isEmpty {
            let olds = Dictionary(was.live.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var part = live
            part.rows = live.rows.filter { olds[$0.id] != $0 }
            let changed = Set(part.rows.map(\.id))
            let now = Set(live.rows.map(\.id))
            if changed.count < live.rows.count, now.count == live.rows.count {
                drawn = part.drawn(on: FaceView.door)
                let fresh = Dictionary(drawn.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let kept = Dictionary((was.shown?.rows ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                drawn.rows = live.rows.compactMap { changed.contains($0.id) ? fresh[$0.id] : kept[$0.id] }
            } else { drawn = live.drawn(on: FaceView.door) }
            if !controlWidths.isEmpty {
                forget((was.shown?.rows ?? []).filter { changed.contains($0.id) || !now.contains($0.id) },
                       keeping: drawn.rows.filter { changed.contains($0.id) }, in: id)
            }
        } else { drawn = live.drawn(on: FaceView.door) }
        drawn.id = id
        return drawn.block != nil || !drawn.rows.isEmpty || drawn.more != nil || drawn.footer?.isEmpty == false ? drawn : nil
    }

    private func forget(_ old: [PartFace.Row], keeping new: [PartFace.Row], in section: String) {
        guard !controlWidths.isEmpty, !old.isEmpty else { return }
        let kept = Set(new.flatMap(\.descendants).filter(Self.measures).map(\.id))
        for row in old.flatMap(\.descendants) where Self.measures(row) && !kept.contains(row.id) {
            controlWidths[FaceItemID(section: section, row: row.id).stateKey] = nil
        }
    }

    private static func lay(_ shown: PartFace.Section, source: PartFace.Section?, reading: Reading) -> FaceDrawn? {
        var section = shown
        let folds = reading.folds
        let finding = !reading.query.isEmpty && section.block == nil && section.style != .flow && section.tools != true
        var matches: [FaceItemID] = []

        func leads(_ row: PartFace.Row) -> Bool {
            guard let found = reading.found, row.id != found else { return false }
            return row.beneath.contains { $0.id == found || leads($0) }
        }
        func append(_ rows: [PartFace.Row], depth: Int, to lines: inout [FaceLine]) {
            for row in rows {
                let item = FaceItemID(section: section.id, row: row.id)
                let found = leads(row)
                lines.append(FaceLine(id: item, row: row, depth: depth, found: found))
                if row.holdsBeneath, found || folds.contains(.row(item)) { append(row.beneath, depth: depth + 1, to: &lines) }
            }
        }
        func find(_ rows: [PartFace.Row], depth: Int) -> [FaceLine] {
            rows.flatMap { row -> [FaceLine] in
                let item = FaceItemID(section: section.id, row: row.id)
                let own = FaceFound.matches(row, reading.query)
                if own { matches.append(item) }
                let beneath = row.holdsBeneath ? find(row.beneath, depth: depth + 1) : []
                guard own || !beneath.isEmpty else { return [] }
                var lines = [FaceLine(id: item, row: row, depth: depth, found: !beneath.isEmpty)]
                if beneath.isEmpty, row.holdsBeneath, folds.contains(.row(item)) || leads(row) {
                    append(row.beneath, depth: depth + 1, to: &lines)
                } else { lines.append(contentsOf: beneath) }
                return lines
            }
        }

        let unfolded = section.folded != true || folds.contains(.section(section.id)) || reading.found != nil
        var hidden = 0
        if let keeping = reading.keeping, !finding, section.folded != true, section.style != .flow, section.style != .waiting,
           section.rows.count > foldAfter + 2, !folds.contains(.more(section.id)) {
            let rest = section.rows.dropFirst(foldAfter)
            let kept = keeping.contains { item in
                item.section == section.id && rest.contains { row in row.containsRow { $0.id == item.row } }
            }
            if !kept { hidden = rest.count }
        }
        var lines: [FaceLine] = []
        if finding {
            lines = find(section.rows, depth: 0)
            let left = Set(lines.filter { $0.depth == 0 }.map(\.id.row))
            section.rows.removeAll { !left.contains($0.id) }
            if lines.isEmpty, section.more == nil { return nil }
        } else if unfolded { append(section.rows.dropLast(hidden), depth: 0, to: &lines) }
        let demanded = lines.filter { $0.row.expands == true && folds.contains(.row($0.id)) }.map(\.row)
        return FaceDrawn(section: section, source: source, open: unfolded || !matches.isEmpty, lines: lines, hidden: hidden,
                         matches: matches, demanded: demanded, finds: finding ? reading.query : "")
    }
}
