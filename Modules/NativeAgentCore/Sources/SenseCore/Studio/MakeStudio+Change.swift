import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Change.swift` | What changed between two versions of a board or sheet, in the words a person would use, and the check that a version the user changed by hand has been seen before anything is laid over it |

extension MakeStudio {
    private static let changesNamed = 4

    func requireSeen(_ meta: Meta, basis: Basis, kept: String) throws {
        guard let newest = meta.versions.last else { return }
        let seen: Int, hand = meta.lastByHand
        switch basis {
        case .anew: return
        case .unread:
            guard let hand else { return }
            seen = meta.versions.last(where: { $0.personEditOf == nil && $0.n < hand })?.n ?? 0
        case .version(let of):
            guard meta.versions.contains(where: { $0.n == of }) else {
                throw Refusal(reason: "unknown_version", message: """
                    \(meta.ref) has no version \(of): it has \(meta.versions.map { String($0.n) }.joined(separator: ", ")). \(kept)
                    """, newest: newest.n)
            }
            guard let hand, hand > of else { return }
            seen = of
        }
        let edited = meta.versions.first { $0.n == hand } ?? newest
        let changes = meta.versions.first(where: { $0.n == seen }).flatMap { changed(meta.ref, from: $0, to: edited) }
        throw Refusal(reason: "changed_by_hand", message: """
            Version \(newest.n) is the newest of \(meta.ref), and the user has changed it by hand \(basis == .unread ? "and this turn has not read it" : "since the version you worked from")\
            \(changes.map { ": " + $0 + "." } ?? ".") \(kept) Read \(url(meta.ref, newest).path), then pass of:\(newest.n).
            """, newest: newest.n)
    }

    package func changed(_ ref: String, from: Version, to: Version) -> String? {
        let type = Self.fileType(url(ref, to))
        guard let before = Self.words(url(ref, from)), let after = Self.words(url(ref, to)) else { return nil }
        let changes: [String]
        if BoardDocument.holdsElements(type: type) {
            guard let old = try? BoardDocument(before), let new = try? BoardDocument(after) else { return nil }
            changes = Self.changes(old, new)
        } else if let delimiter = SheetTable.delimiter(type: type) {
            changes = Self.changes(SheetTable(before, delimiter: delimiter), SheetTable(after, delimiter: delimiter))
        } else if Form(type: type) == .words {
            let old = PieceWords(before).parts.map(\.text), new = PieceWords(after).parts.map(\.text)
            let (gone, come) = (Set(old).subtracting(new), Set(new).subtracting(old))
            changes = new.filter(come.contains).map { "it now says " + Self.quoted($0) } + old.filter(gone.contains).map { "no longer says " + Self.quoted($0) }
        } else { return nil }
        guard !changes.isEmpty else { return nil }
        let more = changes.count - Self.changesNamed
        return changes.prefix(Self.changesNamed).joined(separator: "; ") + (more > 0 ? "; and \(more) more" : "")
    }

    private static func words(_ file: URL) -> String? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= SheetTable.readLimit else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    private static func quoted(_ words: String) -> String {
        "\"" + PartFace.oneLine(NativeAppSecretRedactor.redactText(words), limit: 60) + "\""
    }

    private static func called(_ element: BoardDocument.Element) -> String {
        element.string("text").flatMap { $0.isEmpty ? nil : quoted($0) } ?? element.string("title").flatMap { $0.isEmpty ? nil : quoted($0) } ?? element.string("label").flatMap { $0.isEmpty ? nil : quoted($0) }
            ?? "\(element.type) \(element.id)"
    }

    private static func changes(_ before: BoardDocument, _ after: BoardDocument) -> [String] {
        let marks: Set = ["by", "changedBy"]
        let previous = Dictionary(before.elements.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let present = Set(after.elements.lazy.map(\.id))
        var changes: [String] = []
        for element in after.elements {
            guard let old = previous[element.id] else {
                changes.append("added " + called(element))
                continue
            }
            let now = element.fields.filter { !marks.contains($0.key) }, was = old.fields.filter { !marks.contains($0.key) }
            guard now != was else { continue }
            if element.string("text") != old.string("text") {
                changes.append("\(called(old)) now reads \(quoted(element.string("text") ?? ""))")
            } else if now.filter({ !["x", "y"].contains($0.key) }) == was.filter({ !["x", "y"].contains($0.key) }) {
                changes.append("moved " + called(element))
            } else if element.type == "place", now.filter({ $0.key != "seconds" }) == was.filter({ $0.key != "seconds" }) {
                changes.append("\(called(element)) is now \(Reel.length(element.number("seconds") ?? Reel.usualSeconds)) seconds long")
            } else { changes.append("changed " + called(element)) }
        }
        let stood = before.elements.map(\.id).filter { present.contains($0) }
        if stood != after.elements.map(\.id).filter({ previous[$0] != nil }) { changes.append("the order is another") }
        return changes + before.elements.filter { !present.contains($0.id) }.map { "removed " + called($0) }
    }

    private static func changes(_ before: SheetTable, _ after: SheetTable) -> [String] {
        var changes: [String] = []
        for (index, row) in after.rows.enumerated() {
            guard before.rows.indices.contains(index) else { break }
            let old = before.rows[index].fields
            for column in row.fields.indices {
                let was = old.indices.contains(column) ? old[column].value : "", now = row.fields[column].value
                guard was != now else { continue }
                changes.append("\(after.place(row: index, column: column)) went from \(quoted(was)) to \(quoted(now))")
            }
        }
        let rows = after.rows.count - before.rows.count, columns = after.width - before.width
        if rows != 0 { changes.append("\(abs(rows)) row\(abs(rows) == 1 ? "" : "s") \(rows > 0 ? "added" : "gone")") }
        if columns != 0 { changes.append("\(abs(columns)) column\(abs(columns) == 1 ? "" : "s") \(columns > 0 ? "added" : "gone")") }
        return changes
    }
}
