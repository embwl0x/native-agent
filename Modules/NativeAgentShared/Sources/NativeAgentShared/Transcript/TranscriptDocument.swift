import Foundation

// Blueprint: | `TranscriptDocument.swift` | The conversation as one document on Mac and iPhone: blocks (the line of what the user held as they sent among them, over their words), attachment references (a shown view's and the settings a turn changed among them), the block ids both sides derive |

public struct TranscriptDocument: Equatable, Sendable {
    public var blocks: [TranscriptBlock]
    public var joints: [String: TranscriptJoint]

    public init(blocks: [TranscriptBlock], joints: [String: TranscriptJoint] = [:]) {
        (self.blocks, self.joints) = (blocks, joints)
    }

    public static let empty = TranscriptDocument(blocks: [])
}

public struct TranscriptBlock: Equatable, Sendable, Identifiable {
    public let id: String
    public let messageID: String
    public let role: String
    public var kind: Kind
    public var source: String
    public var lead: Lead
    public var foldGroup: String?
    var answerEdge: AnswerEdge?

    public init(id: String, messageID: String, role: String, kind: Kind, source: String, lead: Lead, foldGroup: String?) {
        self.id = id
        self.messageID = messageID
        self.role = role
        self.kind = kind
        self.source = source
        self.lead = lead
        self.foldGroup = foldGroup
    }

    public enum Kind: Equatable, Sendable {
        case user(runs: [TranscriptRun], tag: Tag?, note: String?)
        case reply(runs: [TranscriptRun], ink: Ink)
        case heading(runs: [TranscriptRun])
        case quote(runs: [TranscriptRun])
        case listItem(marker: String, depth: Int, runs: [TranscriptRun])
        case code(language: String, text: String)
        case foldHeadline(text: String, failed: Bool)
        case foldDetail(text: String, failed: Bool)
        case gap(Date)
        case hand(InHand)
        case change(TranscriptChange)
        case attachment(TranscriptAttachmentRef)
    }

    public enum Ink: Equatable, Sendable { case primary, quiet }

    public struct Tag: Equatable, Sendable {
        public var symbol: String
        public var label: String
        public var automated: Bool

        public init(symbol: String, label: String, automated: Bool) {
            self.symbol = symbol
            self.label = label
            self.automated = automated
        }
    }

    public enum Lead: Equatable, Sendable { case none, message, paragraph, listItem, detail, gap }
}

public struct TranscriptRun: Equatable, Sendable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    var listPrefix = false
    public var code: Bool
    public var strike: Bool
    public var link: URL?
    public var open: OpenWords.Mark?
    public var place: String?

    public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, strike: Bool = false, link: URL? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.strike = strike
        self.link = link
    }
}

public enum TranscriptAttachmentRef: Equatable, Sendable {
    case card(rowID: String, cardID: String)
    case approval(rowID: String)
    case view(rowID: String, view: ShownView)
    case table(ChatMarkdownTable)
    case image(messageID: String, index: Int)
    case voice(messageID: String, index: Int)
    case file(messageID: String, index: Int)
    case envelope(messageID: String)
    case trouble
    case images(messageID: String, indices: [Int])
    case shown(messageID: String, indices: [Int])
    case open(messageID: String, id: String)
    case settings([TranscriptChange])

    public func chosen(among things: [FaceResolvedAttachment]) -> [FaceResolvedAttachment] {
        guard case .shown(let messageID, let indices) = self else { return things }
        let ids = Set(indices.map { TranscriptBlockID.shown(messageID, $0) })
        return things.filter { ids.contains($0.id) }
    }
}

public enum TranscriptBlockID {
    public static func words(_ messageID: String, _ index: Int) -> String { "\(messageID)#\(index)" }
    public static func card(_ cardID: String) -> String { "card-" + cardID }
    public static func approval(_ rowID: String) -> String { "approval-" + rowID }
    public static func view(_ showing: String) -> String { "view-" + showing }
    public static func hand(_ messageID: String) -> String { messageID + "@hand" }
    public static func heard(_ messageID: String, _ index: Int) -> String { "\(messageID)@heard-\(index)" }
    public static let trouble = "trouble"
    public static let gap = "unread"
    public static func change(_ messageID: String, _ index: Int) -> String { "\(messageID)@change-\(index)" }
    public static func settings(_ messageID: String) -> String { messageID + "@settings" }
    public static func open(_ messageID: String, _ id: String) -> String { messageID + "@open-" + id }
    public static func shown(_ messageID: String) -> String { messageID + "@shown" }
    public static func shown(_ messageID: String, _ index: Int) -> String { "\(messageID)@shown-\(index)" }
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

public enum TranscriptMessageID {
    public static func derived(_ id: String) -> UUID {
        StableHash.sha256UUID(utf8: "nativeagent.message:" + id)
    }
}
