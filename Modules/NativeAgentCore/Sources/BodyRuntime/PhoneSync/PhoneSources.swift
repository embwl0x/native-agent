import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `PhoneSources.swift` | `PhoneSources`: what a phone row is drawn from outside its own saved bytes, read at one moment: a Desk item's title, its card with the grants it reads back and the repeats before it, a view's last drawing, a file under it. A drawing says which of them it read and how each read (`Drawn`), and the row stands while every one still reads the same; one that cannot be read now changes nothing |

struct PhoneSources: Sendable {
    enum Source: Codable, Hashable, Sendable {
        case send(String)
        case title(String)
        case card(String)
        case view(ShownView)
        case file(String)
    }

    struct Card: Sendable {
        let interaction: String
        let descriptor: String
        let session: String
        let face: String

        init(_ shown: TranscriptReadout.Card) throws {
            var asked = shown.interaction
            asked.continuation = nil
            interaction = try PhoneRow.text(asked)
            descriptor = try PhoneRow.text(shown.descriptor)
            session = shown.sessionID
            face = try PhoneRow.text(shown.face(answers: nil))
        }
    }

    struct Drawn: Sendable {
        let own: String
        var read: [Source: String]

        init(own: String, read: [Source: String]) {
            (self.own, self.read) = (own, read)
        }

        init?(_ text: String) {
            let parts = text.split(separator: "\n", maxSplits: 1)
            guard let first = parts.first else { return nil }
            own = String(first)
            read = [:]
            guard parts.count == 2 else { return }
            guard let read = try? JSONDecoder().decode([Source: String].self, from: Data(parts[1].utf8)) else { return nil }
            self.read = read
        }

        var text: String? {
            guard !read.isEmpty else { return own }
            return (try? JSONEncoder().encode(read)).map { own + "\n" + String(decoding: $0, as: UTF8.self) }
        }
    }

    static let unread = "unread"

    let sends: [String: String]?
    let titles: [String: String]?
    let views: [String: ViewDrawing]
    let cards: [String: Result<Card, any Error>]
    let files: [String: String]

    init(sends: [String: String]?, titles: [String: String]?, views: [String: ViewDrawing], cards messages: [ChatMessage], files paths: [String]) {
        self.sends = sends
        self.titles = titles
        self.views = views
        cards = Dictionary(messages.compactMap { message in message.inlineCards.first.map { card in (message.id, Result { try Card(card) }) } },
                           uniquingKeysWith: { first, _ in first })
        files = Dictionary(paths.compactMap { path in Self.stamp(path).map { (path, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    func now(_ source: Source) -> String? {
        switch source {
        case .send(let id): return sends.map { $0[id] ?? "" }
        case .title(let handle): return titles.map { Self.title(handle, in: $0) }
        case .file(let path): return files[path]
        case .view(let view):
            guard let drawing = views[view.showing] else { return "" }
            return (try? JSONValue.fromEncodable(drawing).serialize(pretty: false)).map(SHA256Hex.of(utf8:))
        case .card(let row):
            guard let card = cards[row] else { return "" }
            return (try? card.get()).map { SHA256Hex.of(utf8: [$0.interaction, $0.descriptor, $0.session, $0.face].joined(separator: "\n")) }
        }
    }

    func stands(_ drawn: Drawn) -> Bool {
        drawn.read.allSatisfy { source, before in now(source).map { $0 == before } ?? true }
    }

    static func title(_ handle: String, in titles: [String: String]) -> String { titles[handle].map { "=" + $0 } ?? "" }

    private static func stamp(_ path: String) -> String? {
        switch SnapshotTailOpLog.fileStamp(URL(fileURLWithPath: path)) {
        case nil: nil
        case .absent?: ""
        case .present(_, let inode, let bytes, let seconds, let nanoseconds, _, _)?: "\(inode).\(bytes).\(seconds).\(nanoseconds)"
        }
    }
}
