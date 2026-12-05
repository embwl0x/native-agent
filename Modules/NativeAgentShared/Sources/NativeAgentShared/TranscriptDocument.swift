import Foundation

// Blueprint: | `TranscriptDocument.swift` | The conversation as one document on Mac and iPhone: blocks, attachment references, the block ids both sides derive |

/// The conversation as one document. Every row becomes blocks in reading order, and one block is one paragraph of the text view.
/// Place is a text location, never a measured height: block ids are stable across rebuilds, so the view edits only what changed.
public struct TranscriptDocument: Equatable, Sendable {
    public var blocks: [TranscriptBlock]

    public init(blocks: [TranscriptBlock]) {
        self.blocks = blocks
    }

    public static let empty = TranscriptDocument(blocks: [])
}

public struct TranscriptBlock: Equatable, Sendable, Codable, Identifiable {
    /// "<messageID>#" is reserved for word blocks replaced by live replies; attachments use distinct identities.
    public let id: String
    /// The row whose menu, hover bar and first-render receipt this block answers to; a tool run's headline answers to its group id.
    public let messageID: String
    public let role: String
    public var kind: Kind
    /// The markdown this block came from. Copy as Markdown joins the sources of the selected blocks.
    public var source: String
    public var lead: Lead
    public var foldGroup: String?

    public init(id: String, messageID: String, role: String, kind: Kind, source: String, lead: Lead, foldGroup: String?) {
        self.id = id
        self.messageID = messageID
        self.role = role
        self.kind = kind
        self.source = source
        self.lead = lead
        self.foldGroup = foldGroup
    }

    public enum Kind: Equatable, Sendable, Codable {
        case user(runs: [TranscriptRun], tag: Tag?)
        case reply(runs: [TranscriptRun], ink: Ink)
        case heading(runs: [TranscriptRun])
        case quote(runs: [TranscriptRun])
        case listItem(marker: String, depth: Int, runs: [TranscriptRun])
        case code(language: String, text: String)
        case foldHeadline(text: String, failed: Bool)
        case foldDetail(text: String, failed: Bool)
        case gap(Date)
        case attachment(TranscriptAttachmentRef)
    }

    public enum Ink: Equatable, Sendable, Codable { case primary, quiet }

    public struct Tag: Equatable, Sendable, Codable {
        public var symbol: String
        public var label: String
        public var automated: Bool

        public init(symbol: String, label: String, automated: Bool) {
            self.symbol = symbol
            self.label = label
            self.automated = automated
        }
    }

    public enum Lead: Equatable, Sendable, Codable { case none, message, paragraph, listItem, detail, gap }
}

/// One inline run of rendered markdown. Markdown keeps only http, https and mailto links; a platform's own action link (a row's
/// button as words in the document) is the only other scheme a run carries.
public struct TranscriptRun: Equatable, Sendable, Codable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    public var code: Bool
    public var strike: Bool
    public var link: URL?

    public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, strike: Bool = false, link: URL? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.strike = strike
        self.link = link
    }
}

/// What an attachment block shows, as ids and values both platforms carry. Live state (an answered card, a playing note) lives in
/// the platform's model keyed by the block id, never in the view.
public enum TranscriptAttachmentRef: Equatable, Sendable, Codable {
    case card(rowID: String, cardID: String)
    case approval(rowID: String)
    case table(ChatMarkdownTable)
    case image(messageID: String, index: Int)
    case voice(messageID: String, index: Int)
    case file(messageID: String, index: Int)
    case otherRoom(OtherRoomExchange)
    case envelope(messageID: String)
    case trouble
}

/// The ids a block takes from its row. The builder names blocks by them and the Mac's attachment face keys what it resolved by the
/// same strings, so both read them here.
public enum TranscriptBlockID {
    /// A row's words, one per piece: "<messageID>#<index>". The first also names a live waiting line and an envelope.
    public static func words(_ messageID: String, _ index: Int) -> String { "\(messageID)#\(index)" }
    public static func card(_ cardID: String) -> String { "card-" + cardID }
    public static func approval(_ rowID: String) -> String { "approval-" + rowID }
    public static let trouble = "trouble"
}

public enum TranscriptAttachmentKind: String, Sendable {
    case image, voice, file

    public init(type: String) {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "audio": self = .voice
        case "image": self = .image
        default: self = .file
        }
    }

    public func blockID(messageID: String, index: Int) -> String { "\(messageID)@\(rawValue)-\(index)" }
}

/// The UUID a Mac transcript row goes by on the phone when its own id is not one: name-based on the id, so every snapshot names the
/// same message. The Mac's phone projection (`NativeAgentEngine.phoneMessageID`) derives the same value and passes real UUIDs through.
public enum TranscriptMessageID {
    public static func derived(_ id: String) -> UUID {
        StableHash.sha256UUID(utf8: "nativeagent.message:" + id)
    }
}
