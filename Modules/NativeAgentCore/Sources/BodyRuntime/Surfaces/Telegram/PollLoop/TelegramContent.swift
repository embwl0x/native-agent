import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TelegramContent.swift` | What a Telegram message carries beside its words, read once for a message, the one it answers and a forwarded one: the things to fetch, a place, contact card, poll or sticker in words, and what kind of thing cannot be read here |

struct TelegramContent: Equatable, Sendable {
    struct Thing: Equatable, Sendable {
        let kind: String
        let fileID: String
        let unique: String?
        let mime: String?
        let size: Int?
        let filename: String?
        let name: String

        var media: TelegramMediaAttachment {
            TelegramMediaAttachment(kind: kind, fileId: fileID, mimeType: mime, sizeBytes: size, captureFilename: filename)
        }
    }

    struct Fact: Equatable, Sendable {
        let what: String
        let words: String
    }

    private(set) var things: [Thing] = []
    private(set) var facts: [Fact] = []
    private(set) var sticker: String?
    private(set) var unread: [String] = []

    private static let files = [("voice", "a voice note"), ("audio", "an audio file"), ("video", "a video"), ("video_note", "a video note"),
                                ("animation", "an animation"), ("document", "a file")]
    private static let unreadable = ["story": "a story", "game": "a game", "paid_media": "paid media", "checklist": "a checklist",
                                     "giveaway": "a giveaway", "giveaway_winners": "a giveaway's winners", "invoice": "an invoice"]

    init(_ fields: [String: JSONValue], anyKind: Bool) {
        let sizes = (fields["photo"]?.arrayValue ?? []).compactMap(\.objectValue)
        if let best = sizes.max(by: { Self.pixels($0) < Self.pixels($1) }), let photo = Self.thing(best, kind: "photo", name: "a picture") {
            things.append(photo)
        }
        for (kind, noun) in Self.files where kind != "document" || fields["animation"] == nil {
            guard let file = fields[kind]?.objectValue else { continue }
            let named = InHand.writer(file["file_name"]?.stringValue).map { noun + " named " + $0 } ?? noun
            guard let thing = Self.thing(file, kind: kind, name: named) else { continue }
            if anyKind || ["voice", "audio"].contains(kind) || thing.media.readableTypeAndMime != nil { things.append(thing) }
            else { unread.append(named + ": from someone who is not the user only pictures, sound, text, PDF and Word files are taken") }
        }
        if let sent = fields["sticker"]?.objectValue {
            sticker = "[Sticker" + (sent["emoji"]?.nonblankString.map { " " + $0 } ?? "") + "]"
            let moves = sent["is_animated"] == .bool(true) || sent["is_video"] == .bool(true)
            if let still = moves ? sent["thumbnail"]?.objectValue : sent, let picture = Self.thing(still, kind: "photo", name: "a picture of a sticker") {
                things.append(picture)
            }
        }
        if let venue = fields["venue"]?.objectValue {
            facts.append(.init(what: "A place", words: [venue["title"]?.stringValue, venue["address"]?.stringValue,
                venue["location"]?.objectValue.flatMap(Self.coordinates)].compactMap { $0 }.joined(separator: "\n")))
        } else if let here = fields["location"]?.objectValue, let at = Self.coordinates(here) {
            facts.append(.init(what: here["live_period"] == nil ? "A place" : "A live location, as it was when it was sent", words: at))
        }
        if let card = fields["contact"]?.objectValue {
            facts.append(.init(what: "A contact card", words: [TelegramReplyContext.name(of: card), card["phone_number"]?.stringValue,
                card["vcard"]?.stringValue].compactMap { $0 }.joined(separator: "\n")))
        }
        if let poll = fields["poll"]?.objectValue {
            facts.append(.init(what: "A poll", words: ([poll["question"]?.stringValue]
                + (poll["options"]?.arrayValue ?? []).map { $0.objectValue?["text"]?.stringValue.map { "- " + $0 } }).compactMap { $0 }.joined(separator: "\n")))
        }
        if let dice = fields["dice"]?.objectValue {
            facts.append(.init(what: "A roll", words: (dice["emoji"]?.stringValue ?? "") + " " + (dice["value"]?.integerValue.map(String.init) ?? "")))
        }
        for (key, noun) in Self.unreadable.sorted(by: { $0.key < $1.key }) where fields[key] != nil {
            unread.append(noun + ": Telegram gives a bot nothing of it to read")
        }
    }

    var lines: [String] { facts.map(\.words) + (sticker.map { [$0] } ?? []) + things.map { "(with " + $0.name + ")" } + unread.map { "(" + $0 + ")" } }

    private static func thing(_ file: [String: JSONValue], kind: String, name: String) -> Thing? {
        guard let id = file["file_id"]?.nonblankString else { return nil }
        return Thing(kind: kind, fileID: id, unique: file["file_unique_id"]?.stringValue, mime: file["mime_type"]?.nonblankString,
                     size: file["file_size"]?.integerValue.flatMap(Int.init(exactly:)), filename: file["file_name"]?.stringValue, name: name)
    }

    private static func pixels(_ size: [String: JSONValue]) -> Double {
        Double(size["width"]?.integerValue ?? 0) * Double(size["height"]?.integerValue ?? 0)
    }

    private static func coordinates(_ location: [String: JSONValue]) -> String? {
        guard let latitude = number(location["latitude"]), let longitude = number(location["longitude"]) else { return nil }
        return "latitude \(latitude), longitude \(longitude)"
    }

    private static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case .double(let number)?: number
        case .int(let number)?: Double(number)
        default: nil
        }
    }
}
