import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TelegramSaying.swift` | `TelegramSaying`: everything a Telegram user did in one act, read from one message and the parts that belong to it: what they said in their own words, the things it brings (those of the message it answers too), what it hands over from others with who wrote it, and what could not be read; what the sender forwarded is handed over, whoever wrote it first |

struct TelegramSaying: Sendable {
    enum Author: Equatable, Sendable {
        case sender, agent, other(String, Int64?)

        var name: String {
            switch self {
            case .sender: "the sender of this message"
            case .agent: "you"
            case .other(let name, let id): name + (id.map { " (Telegram \($0))" } ?? "")
            }
        }
    }

    struct Thing: Sendable {
        let media: TelegramMediaAttachment
        let name: String
        let isSpoken: Bool
        var kept: URL? = nil
        var digest: String? = nil
    }

    struct Sent: Sendable {
        var words: String?
        var file: URL?
        var digest: String? = nil
    }

    static let shared = "Shared from Telegram."

    private(set) var own: String?
    private(set) var handed: [InHand.Part] = []
    private(set) var things: [Thing] = []
    private(set) var unread: [String] = []
    let isOthers: Bool

    init(_ message: TelegramMessage, bot: String, anyKind: Bool, sent: [Int: Sent]) {
        let parts = message.all
        isOthers = !parts.contains(where: \.isOwn)
        var said: [String] = [], answered: Set<Int> = []
        for part in parts {
            let fields = part.fields
            if let reply = part.replyTo, answered.insert(reply.messageId).inserted {
                answer(reply, of: part, bot: bot, anyKind: anyKind, sent: sent[reply.messageId])
            } else if let elsewhere = fields["external_reply"]?.objectValue {
                let content = TelegramContent(elsewhere, anyKind: anyKind)
                take(content, spoken: false)
                hand("A message from another chat this one answers", Self.author(elsewhere, origin: "origin", sender: part.fromUserId, bot: bot),
                     Self.quote(part), content.lines)
            }
            let author = Self.author(fields, sender: part.fromUserId, bot: bot), content = TelegramContent(fields, anyKind: anyKind)
            take(content, spoken: part.isOwn)
            if part.isOwn {
                said += [part.said, content.sticker].compactMap { $0 }
                for fact in content.facts { hand(fact.what, author, fact.words) }
                unread += content.unread
            } else {
                hand("A message the sender forwarded", author, part.said, content.lines)
            }
        }
        own = said.joined(separator: "\n\n").trimmedNonEmpty
        if let before = message.before {
            hand("This message as it read before its sender changed it", .sender, before)
        }
    }

    var isEmpty: Bool { own == nil && handed.isEmpty && things.isEmpty && unread.isEmpty }
    var words: String { own ?? (things.isEmpty || isOthers ? Self.shared : "") }
    var label: String { words.isEmpty ? "(" + things.map(\.name).joined(separator: ", ") + ")" : words }
    var others: String { handed.map(\.words).joined(separator: "\n\n") }

    var inHand: InHand? {
        InHand.handed(handed + (unread.isEmpty ? [] : [.init(what: "What of this message could not be read", writer: "NativeAgent",
                                                             words: unread.joined(separator: "\n"))]), in: "Telegram")
    }

    mutating func heard(_ words: String) { own = (own.map { $0 + "\n\n" } ?? "") + words }
    mutating func couldNotRead(_ why: String) { unread.append(why) }

    private mutating func hand(_ what: String, _ author: Author, _ words: String?, _ lines: [String] = []) {
        let whole = ((words.trimmedNonEmpty.map { [$0] } ?? []) + lines).joined(separator: "\n")
        handed.append(.init(what: what, writer: author.name, words: whole.isEmpty ? "(Telegram gave nothing of it)" : whole))
    }

    private mutating func take(_ content: TelegramContent, spoken: Bool) {
        things += content.things.map { thing in
            Thing(media: !spoken && ["voice", "video_note"].contains(thing.kind) ? thing.media.asFile : thing.media, name: thing.name,
                  isSpoken: spoken && ["voice", "video_note"].contains(thing.kind))
        }
    }

    private mutating func answer(_ reply: TelegramReplyContext, of part: TelegramMessage, bot: String, anyKind: Bool, sent: Sent?) {
        let fields = reply.extras?.objectValue ?? [:]
        guard fields["forum_topic_created"] == nil else { return }
        let chat = fields["sender_chat"]?.objectValue
        let from: Author = if let chat {
            .other(InHand.writer(chat["title"]?.stringValue) ?? "another chat", chat["id"]?.integerValue)
        } else {
            reply.fromUserId.map(String.init) == bot ? .agent
                : reply.fromUserId != nil && reply.fromUserId == part.fromUserId ? .sender
                : .other(InHand.writer(reply.fromName) ?? "someone else in this chat", reply.fromUserId.map { Int64($0) })
        }
        let content = TelegramContent(fields, anyKind: anyKind)
        let sent = from == .agent && (reply.chatId == nil || reply.chatId == part.chatId) ? sent : nil
        if let file = sent?.file {
            things.append(.init(media: TelegramMediaAttachment(kind: "document", fileId: file.path, captureFilename: file.lastPathComponent),
                                name: "a file named " + file.lastPathComponent, isSpoken: false, kept: file, digest: sent?.digest))
        } else {
            take(content, spoken: false)
        }
        let quote = Self.quote(part)
        hand(quote == nil ? "The message this one answers" : "The part of a message this one answers",
             Self.author(fields, from: from, sender: part.fromUserId, bot: bot),
             quote ?? reply.previewText ?? sent?.words,
             sent?.file.map { ["(with the file " + $0.lastPathComponent + ")"] } ?? content.lines)
    }

    private static func quote(_ part: TelegramMessage) -> String? {
        part.fields["quote"]?.objectValue?["text"]?.stringValue.trimmedNonEmpty
    }

    private static func author(_ fields: [String: JSONValue], from: Author = .sender, origin key: String = "forward_origin",
                               sender: Int?, bot: String) -> Author {
        if let origin = fields[key]?.objectValue {
            if let user = origin["sender_user"]?.objectValue {
                let id = user["id"]?.integerValue
                if id.map(String.init) == bot { return .agent }
                if let id, let sender, id == Int64(sender) { return .sender }
                return .other(TelegramReplyContext.name(of: user) ?? "someone whose name Telegram did not give", id)
            }
            let place = (origin["sender_chat"] ?? origin["chat"])?.objectValue
            let names = [origin["sender_user_name"], place?["title"], origin["author_signature"]].compactMap { InHand.writer($0?.stringValue) }
            return .other(names.isEmpty ? "someone whose name Telegram did not give" : names.joined(separator: ", "), place?["id"]?.integerValue)
        }
        if let through = fields["via_bot"]?.objectValue {
            return .other("the inline bot " + (TelegramReplyContext.name(of: through) ?? "the sender used"), through["id"]?.integerValue)
        }
        return from
    }
}
