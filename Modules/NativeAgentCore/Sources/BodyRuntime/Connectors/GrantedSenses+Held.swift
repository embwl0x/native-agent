import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `GrantedSenses+Held.swift` | What each granted source last held, as digests in a private file, and what a new reading changes against it: a first reading is silent, a rewrite of the same content is nothing, each change keeps a name of its own however it is told, and what is waiting to be told is saved with the reading it came from |

extension GrantedSenses {
    struct Awaiting: Codable, Sendable, Equatable {
        let record: String
        let index: Int
        let room: Int
        let row: Int64?
    }

    struct Supplement: Codable, Sendable, Equatable {
        let target: Awaiting
        let summary: String
    }

    struct Mark: Codable, Sendable, Equatable {
        var digest: String
        var ends: Date?
        var place: String?
        var words: String?
        var outside: Bool?
        var awaiting: Awaiting?
    }

    struct Held: Codable, Sendable, Equatable {
        var schema = 1
        var generation = Int(Date().timeIntervalSince1970)
        var readAt: Date
        var through: Date?
        var event: UInt64?
        var folder: String?
        var resting: Bool?
        var telling: [Happening]?
        var supplements: [Supplement]?
        var marks: [String: Mark] = [:]
    }

    struct Item: Sendable {
        let id: String
        let digest: String
        let words: String
        let outside: Bool
        var names: [String] = []
        var summary: String?
        var earlier: String?
        var who: String?
        var letter: Happening.Letter?
        var starts: Date?
        var ends: Date?
        var born: Date?
        var place: String?
    }

    enum Departure: Sendable { case moved(String, digest: String), done, removed, unknown }

    struct Reading: Sendable {
        var items: [Item]
        var departed: [String: Departure] = [:]
        var at: Date
        var through: Date?
    }

    struct Change: Sendable {
        let id: String
        let digest: String
        let words: String
        let outside: Bool
        var summary: String?
        var who: String?
        var letter: Happening.Letter?
    }

    struct News: Sendable {
        var changes: [Change] = []
        var next: Held
        var changed = true
        var heard: Set<String> = []
        var mine: [OwnPIMWrites.Write] = []
    }

    private static let toldApart = 3

    private static func file(_ sense: Sense, dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("senses/granted", isDirectory: true).appendingPathComponent(sense.key + ".json")
    }

    static func held(_ sense: Sense, dataRoot: URL) throws -> Held? {
        let data: Data
        do { data = try Data(contentsOf: file(sense, dataRoot: dataRoot)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        guard let held = try? JSONDecoder().decode(Held.self, from: data), held.schema == 1 else {
            ModuleLog.app("[senses] What %@ last held is damaged; the next reading is held instead, and nothing in it is told as new.", sense.name)
            return nil
        }
        return held
    }

    static func keep(_ held: Held, of sense: Sense, dataRoot: URL) throws {
        let url = file(sense, dataRoot: dataRoot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard NativePrivateFile.write(try JSONEncoder().encode(held), to: url) else {
            throw PersistenceCoreError.ioFailure("What I last held could not be saved at \(url.path).")
        }
    }

    static func forget(_ sense: Sense, dataRoot: URL) throws {
        do { try FileManager.default.removeItem(at: file(sense, dataRoot: dataRoot)) } catch CocoaError.fileNoSuchFile {}
    }

    static func forgetFolders(besides shared: [Sense], dataRoot: URL) throws {
        let folder = dataRoot.appendingPathComponent("senses/granted", isDirectory: true)
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch CocoaError.fileReadNoSuchFile { return }
        let kept = Set(shared.map { $0.key + ".json" })
        for name in names where name.hasPrefix(Source.files.rawValue + "-") && name.hasSuffix(".json") && !kept.contains(name) {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static func digest(_ parts: [String]) -> String { String(SHA256Hex.of(utf8: parts.joined(separator: "\u{1f}")).prefix(32)) }

    static func compare(_ reading: Reading, held: Held?, sense: Sense, mine: [OwnPIMWrites.Write]) -> News {
        var next = Held(generation: held.map { $0.generation + 1 } ?? Int(reading.at.timeIntervalSince1970), readAt: reading.at, through: reading.through)
        for item in reading.items {
            next.marks[item.id] = Mark(digest: item.digest, ends: item.ends, place: item.place,
                                       words: [.calendar, .reminders].contains(sense.source) ? item.words : nil,
                                       outside: item.outside)
        }
        guard let held, held.resting != true else { return News(next: next) }
        var news = News(next: next)
        func own(_ id: String, _ version: String) -> Bool {
            let base = String(id.prefix { $0 != "@" })
            guard let write = mine.first(where: { $0.id == base && $0.version == version }) else { return false }
            news.mine.append(write)
            return true
        }
        var absent: [String: [String]] = [:]
        for (id, mark) in held.marks where next.marks[id] == nil { absent[mark.digest, default: []].append(id) }
        var renamed: Set<String> = []
        for item in reading.items {
            let was = held.marks[item.id]
            if let was {
                if let target = was.awaiting, let row = target.row, row == item.letter?.mail?.row {
                    if let summary = item.summary {
                        news.heard.formUnion([item.id] + item.names)
                        if news.next.supplements == nil { news.next.supplements = [] }
                        news.next.supplements?.append(Supplement(target: target, summary: String(summary.prefix(max(0, target.room)))))
                    } else {
                        news.next.marks[item.id]?.awaiting = target
                    }
                }
                guard was.digest != item.digest else { continue }
            } else if let earlier = item.earlier, held.marks[earlier] != nil {
                renamed.insert(earlier)
                continue
            } else if let old = absent[item.digest]?.popLast() {
                renamed.insert(old)
                continue
            } else if let through = held.through, let starts = item.starts, starts >= through, item.born.map({ $0 <= held.readAt }) ?? true {
                continue
            }
            news.heard.formUnion([item.id] + item.names)
            if own(item.id, item.digest) { continue }
            news.changes.append(change(item, was: was, since: held.readAt, source: sense.source))
        }
        for (id, mark) in held.marks where next.marks[id] == nil && !renamed.contains(id) {
            let departure = reading.departed[id]
            switch departure {
            case nil, .unknown?:
                if mark.ends.map({ $0 > reading.at }) ?? true { news.next.marks[id] = mark }
                continue
            case .done? where mark.ends.map({ $0 <= reading.at }) == true: continue
            case .done?, .removed?, .moved?: break
            }
            news.heard.insert(id)
            let version = switch departure {
            case .moved(_, let digest)?: digest
            case .done?: OwnPIMWrites.done
            case .removed?, .unknown?, nil: OwnPIMWrites.gone
            }
            if own(id, version) { continue }
            guard let words = mark.words, let said = departed(departure, words: words, source: sense.source) else { continue }
            news.changes.append(Change(id: id, digest: "gone:" + mark.digest, words: said, outside: mark.outside != false))
        }
        news.changed = news.next.marks != held.marks || reading.at.timeIntervalSince(held.readAt) >= 3_600
        return news
    }

    private static func change(_ item: Item, was: Mark?, since: Date, source: Source) -> Change {
        let before = (was?.words).flatMap { $0 == item.words ? nil : ". It was: " + $0 } ?? ""
        let words = switch source {
        case .calendar: (was != nil || item.id.contains("@") ? "Changed in the calendar: "
            : item.born.map({ $0 <= since }) == true ? "Now in the calendar: " : "New in the calendar: ") + item.words + before
        case .reminders: (was == nil ? "New reminder: " : "Reminder changed: ") + item.words + before
        case .mail, .messages, .files: item.words
        }
        return Change(id: item.id, digest: item.digest, words: words, outside: item.outside || was.map { $0.outside != false } ?? false,
                      summary: item.summary, who: item.who, letter: item.letter)
    }

    private static func departed(_ departure: Departure?, words: String, source: Source) -> String? {
        switch (departure, source) {
        case (.moved(let now, _)?, _): "Moved: " + now + ". It was: " + words
        case (.done?, .reminders): "Reminder completed: " + words
        case (.removed?, .reminders): "Reminder deleted: " + words
        case (.removed?, .calendar): "No longer in the calendar: " + words
        default: nil
        }
    }

    static func happenings(_ news: News, of sense: Sense, keeping next: inout Held) -> [Happening] {
        let door = sense.source.rawValue, prefix = "granted:\(sense.key):\(news.next.generation):"
        func whose(_ change: Change) -> [String] {
            guard change.outside else { return [] }
            if let folder = sense.folder { return [WhoseWords.line("shared folder " + folder.name)] }
            return [WhoseWords.line(([door] + [change.letter?.from ?? change.who].compactMap { $0 }).joined(separator: " from "))]
        }
        func name(_ change: Change) -> String { String(SHA256Hex.of(utf8: change.id).prefix(16)) + ":" + change.digest }
        return groups(of: news.changes).map { changes in
            let first = changes[0], single = changes.count == 1
            let voices = Set(changes.compactMap(\.who))
            let who = voices.count == 1 && changes.allSatisfy { $0.who != nil } ? voices.first ?? "world"
                : voices.isEmpty ? "world" : "\(voices.count) people"
            let subject = single ? door + ":" + (first.letter?.id ?? String(SHA256Hex.of(utf8: first.id).prefix(16))) : door
            let once = prefix + (single ? name(first) : "all:" + digest(changes.map(name).sorted()))
            let outside = Array(Set(changes.flatMap(whose))).sorted()
            if first.letter == nil {
                let lines = changes.map { String($0.words.prefix(Happening.wordsLimit)) }
                return Happening(.world, subject: subject, door: door, who: who,
                    words: single ? first.words : "\(changes.count) changes in \(sense.name). " + lines.joined(separator: " | "),
                    content: single ? first.words : changes.map { told($0) }.joined(separator: "\n"), once: once, whose: outside)
            }
            var happening = Happening(.world, subject: subject, door: door, who: who, words: "", once: once, whose: outside)
            let parts = changes.enumerated().compactMap { index, change -> (Happening.Letter, String)? in
                guard let letter = change.letter else { return nil }
                let text = told(change, single: single)
                if let mail = letter.mail, change.summary == nil {
                    let room = single ? Happening.contentLimit - text.count - 1 : reserve
                    next.marks[change.id]?.awaiting = Awaiting(record: happening.id, index: index, room: room, row: mail.row)
                }
                return (letter, text)
            }
            happening.setLetters(parts)
            return happening
        }
    }

    private static let reserve = 200

    private static func told(_ change: Change, single: Bool = false) -> String {
        let limit = single ? Happening.contentLimit : Happening.contentLimit / 2 - 1
        guard change.letter?.mail != nil else { return String(change.words.prefix(limit)) }
        let heading = String(change.words.prefix(limit - reserve - 1))
        return heading + (change.summary.map { "\n" + $0.prefix(limit - heading.count - 1) } ?? "")
    }

    private static func groups(of changes: [Change]) -> [[Change]] {
        guard changes.count > toldApart else { return changes.map { [$0] } }
        var groups: [[Change]] = [], room = 0
        for change in changes {
            let length = told(change).count + 1 + (change.letter?.mail != nil && change.summary == nil ? reserve + 1 : 0)
            if length > room {
                groups.append([])
                room = Happening.contentLimit
            }
            groups[groups.count - 1].append(change)
            room -= length
        }
        return groups
    }
}
