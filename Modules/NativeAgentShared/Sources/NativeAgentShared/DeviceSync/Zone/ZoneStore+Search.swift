import Foundation
// Blueprint: | `ZoneStore+Search.swift` | The phone's local index of visible words and file names, filled as records are read and invalidated by replacement. A page walks by date and record name, opening only candidates and records not indexed yet |

#if os(iOS)
extension ZoneStore {
    public struct SearchPlace: Equatable, Sendable {
        let date: Double
        let name: String
    }

    public struct SearchText: Sendable {
        let name: String
        let seal: String
        let words: String
        let files: String

        public init(_ thing: ZoneThing, words: [String], files: [String]) {
            name = thing.name
            seal = thing.seal
            self.words = words.joined(separator: "\n")
            self.files = files.joined(separator: "\n")
        }
    }

    public func index(_ texts: [SearchText]) throws {
        guard !texts.isEmpty else { return }
        try database.write { run in
            for text in texts {
                _ = try run("UPDATE thing SET words=?, filenames=? WHERE name=? AND seal=? AND filenames IS NULL",
                            [.text(text.words), .text(text.files), .text(text.name), .text(text.seal)])
            }
        }
    }

    public func search(_ words: FindWords, before place: SearchPlace?) throws
        -> (records: [ZoneThing], unindexed: Set<String>, next: SearchPlace?) {
        let count = 64
        var values: [ZoneDatabase.Value] = [.text(ZoneThing.Kind.message.rawValue)]
        if let place { values += [.real(place.date), .text(place.name)] }
        let before = place == nil ? "" : " AND (at, name) < (?, ?)"
        let rows = try database.read("""
            SELECT at, name, words, filenames FROM thing WHERE kind = ?\(before) ORDER BY at DESC, name DESC LIMIT \(count + 1)
            """, values)
        var names: [ZoneDatabase.Value] = [], unindexed = Set<String>()
        var last: SearchPlace?
        for row in rows.prefix(count) {
            guard let date = row[0].real, let name = row[1].text else { throw CocoaError(.fileReadCorruptFile) }
            last = SearchPlace(date: date, name: name)
            if let text = row[2].text, let files = row[3].text {
                guard words.first(in: text) != nil || words.first(in: files) != nil else { continue }
            } else { unindexed.insert(name) }
            names.append(.text(name))
        }
        let next = rows.count > count ? last : nil
        guard !names.isEmpty else { return ([], unindexed, next) }
        let slots = Array(repeating: "?", count: names.count).joined(separator: ",")
        let records = try database.read("""
            SELECT \(Self.displayColumns) FROM thing WHERE name IN (\(slots)) ORDER BY at DESC, name DESC
            """, names).map { row in
                guard let thing = Self.thing(row) else { throw CocoaError(.fileReadCorruptFile) }
                return thing
            }
        return (records, unindexed, next)
    }
}
#endif
