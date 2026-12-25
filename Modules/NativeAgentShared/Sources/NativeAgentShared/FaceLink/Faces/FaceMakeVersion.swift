import Foundation
// Blueprint: | `FaceMakeVersion.swift` | Make version identity, the title a person would call it by, what was asked for, and what it is before it is opened: its file type, its own size and a video's length; the file name it goes out under; whether it can be made again, and the pictures and settings it was made with; what was said to have changed; what the user said of it, by the message and the spot, and the names of the files it was made by; whether it is changed by hand where it is drawn, whether it is a live view, and whether it is a film of places |

public struct FaceMakeVersion: Codable, Sendable, Equatable {
    public struct Said: Codable, Sendable, Equatable {
        public var message: String
        public var spot: InHand.Spot?
        public var conversation: String?
        public init(message: String, spot: InHand.Spot?, conversation: String? = nil) {
            (self.message, self.spot, self.conversation) = (message, spot, conversation)
        }
    }

    public var reference: String
    public var version: String
    public var title: String
    public var date: Date?
    public var prompt: String?
    public var kind: String?
    public var type: String?
    public var width: Double?
    public var height: Double?
    public var seconds: Double?
    public var makesAgain: Bool?
    public var sources: [String]?
    public var settings: String?
    public var changed: String?
    public var said: [Said]?
    public var madeBy: [String]?
    public init(reference: String, version: String, title: String, date: Date?, prompt: String? = nil, kind: String? = nil,
                type: String? = nil, width: Double? = nil, height: Double? = nil, seconds: Double? = nil, makesAgain: Bool? = nil,
                sources: [String]? = nil, settings: String? = nil, changed: String? = nil, said: [Said]? = nil, madeBy: [String]? = nil) {
        self.reference = reference
        self.version = version
        self.title = title
        self.date = date
        self.prompt = prompt
        self.kind = kind
        self.type = type
        self.width = width
        self.height = height
        self.seconds = seconds
        self.makesAgain = makesAgain
        self.sources = sources
        self.settings = settings
        self.changed = changed
        self.said = said
        self.madeBy = madeBy
    }

    public var fileName: String { Self.fileName(title, type: type) }

    public static func fileName(_ title: String, type: String?) -> String {
        let words = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.newlines).union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "….").union(.whitespaces))
        let name = String((words.isEmpty ? "Piece" : words).prefix(80))
        let type = type == Reel.type ? Reel.leavesAs : type
        guard let type, !type.isEmpty, (name as NSString).pathExtension.lowercased() != type else { return name }
        return name + "." + type
    }

    public var handle: String { reference + "/" + version }

    public var changesByHand: Bool {
        kind == BoardDocument.type || isReel || type.flatMap(SheetTable.delimiter(type:)) != nil
    }

    public var isView: Bool { type == BoardDocument.viewType }
    public var isReel: Bool { type == Reel.type }
}
