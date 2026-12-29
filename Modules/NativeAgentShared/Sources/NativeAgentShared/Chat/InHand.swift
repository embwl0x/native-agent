import CoreGraphics
import Foundation
// Blueprint: | `InHand.swift` | `InHand`: the one thing the user holds in a conversation, words selected there or one thing by its name (a Desk item with the question it asks among them, `asked` naming that very question by the waiting row it is and its words), by the message, block and place it stands at and never by a character range, or, for a piece in Make, by its ref and version; or a thing from outside every conversation (`outside`), words selected in another app, what stood under the pointer, what a message hands over from others or a notification, which carries the conversation and message it names until the body looks them up; a chart reading frozen at the press (`Point`), an area of a picture or of one moment of a movie as parts of the whole (`Spot`), with the revision of the copy on screen and the file the body found it in; how it goes with a message from the phone; its words whole up to what a window carries, so the body can take secrets out before anything is shortened; the line it is shown as, cut at a word; what stands in its place when its words are gone; and, on the message it was sent with, the sentence the body told the agent once, unreadable to everyone when what the user would see beside it is missing |

public struct InHand: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case words, message, picture, file, step, row, code, view, exchange, item, thing, alert

        public var symbol: String {
            switch self {
            case .words: "text.quote"
            case .message: "text.bubble"
            case .picture: "photo"
            case .file: "doc"
            case .step: "checklist"
            case .row: "tablecells"
            case .code: "curlybraces"
            case .view: "macwindow"
            case .exchange: "bubble.left.and.bubble.right"
            case .item: "arrowshape.turn.up.left"
            case .thing: "cursorarrow.rays"
            case .alert: "bell"
            }
        }
    }

    public struct Place: Codable, Hashable, Sendable {
        public var block: String
        public var offset: Int
        public init(block: String, offset: Int = 0) { (self.block, self.offset) = (block, offset) }
    }

    public struct Source: Codable, Hashable, Sendable {
        public var app: String
        public var bundle: String?
        public var window: String?
        public init(app: String, bundle: String? = nil, window: String? = nil) { (self.app, self.bundle, self.window) = (app, bundle, window) }
    }

    public enum Rendition: Codable, Hashable, Sendable {
        case file(String)
        case chat(String)
        case smaller(String)
        case reel(String)
        case unknown

        public static func revision(size: Int, changed: Date) -> String {
            "\(size)-\(Int64(changed.timeIntervalSince1970 * 1_000_000))"
        }

        public static func revision(of file: URL) throws -> String {
            let facts = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard let size = facts.fileSize, let changed = facts.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
            return revision(size: size, changed: changed)
        }

        public func matches(_ file: URL) -> Bool {
            switch self {
            case .file(let stamp), .smaller(let stamp): return (try? Self.revision(of: file)) == stamp
            case .chat(let digest):
                guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
                return SHA256Hex.of(bytes) == digest
            case .reel, .unknown: return false
            }
        }
    }

    public struct Spot: Codable, Hashable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var at: Double?
        public var rendition: Rendition?

        public init?(_ area: CGRect, at moment: Double? = nil) {
            let area = area.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard area.width >= 0.01, area.height >= 0.01 else { return nil }
            func part(_ value: CGFloat) -> Double { (Double(value) * 1000).rounded() / 1000 }
            (x, y, width, height) = (part(area.minX), part(area.minY), part(area.width), part(area.height))
            at = moment.map { ($0 * 100).rounded() / 100 }
        }

        public var area: CGRect { CGRect(x: x, y: y, width: width, height: height).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)) }
        public var words: String { [x, y, width, height].map { String($0) }.joined(separator: ", ") }
    }

    public struct Point: Codable, Hashable, Sendable {
        public var series: String
        public var x: String
        public var value: String
        public var column: Int?
        public var drawing: String?
        public var showing: String?
        public var at: String?

        public init(series: String, x: String, value: String, column: Int? = nil, drawing: String? = nil, showing: String? = nil, at: String? = nil) {
            self.series = series
            self.x = x
            self.value = value
            self.column = column
            self.drawing = drawing
            self.showing = showing
            self.at = at
        }

        public var line: String { [series, x, value].filter { !$0.isEmpty }.joined(separator: " · ") }
    }

    public static let carryLimit = 16_000
    public static let wordsLimit = 2_000
    public static let lineLimit = 64

    public var kind: Kind
    public var line: String
    public var message: String
    public var through: String?
    public var start: Place?
    public var end: Place?
    public var words: String?
    public var cut: Bool?
    public var page: String?
    public var session: String?
    public var from: Source?
    public var told: String?
    public var point: Point?
    public var crossing: AnswerEdge.Crossing?
    public var spot: Spot?
    public var path: String?
    public var attachment: String?
    public var made: MadeVersion?

    public init(_ kind: Kind, line: String, message: String, through: String? = nil, start: Place? = nil, end: Place? = nil,
                words: String? = nil, page: String? = nil, session: String? = nil, from: Source? = nil) {
        self.kind = kind
        self.message = message
        self.through = through == message ? nil : through
        self.start = start
        self.end = end
        self.page = page
        self.session = session
        self.from = from
        self.line = String(line.prefix(Self.wordsLimit))
        if let words {
            let head = words.prefix(Self.carryLimit)
            if head.endIndex == words.endIndex { self.words = words }
            else {
                self.words = String(TextBoundary.words(head))
                cut = true
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        kind = try fields.decode(Kind.self, forKey: .kind)
        line = try fields.decode(String.self, forKey: .line)
        message = try fields.decode(String.self, forKey: .message)
        through = try fields.decodeIfPresent(String.self, forKey: .through)
        start = try fields.decodeIfPresent(Place.self, forKey: .start)
        end = try fields.decodeIfPresent(Place.self, forKey: .end)
        words = try fields.decodeIfPresent(String.self, forKey: .words)
        cut = try fields.decodeIfPresent(Bool.self, forKey: .cut)
        page = try fields.decodeIfPresent(String.self, forKey: .page)
        session = try fields.decodeIfPresent(String.self, forKey: .session)
        from = try fields.decodeIfPresent(Source.self, forKey: .from)
        told = try fields.decodeIfPresent(String.self, forKey: .told)
        point = try fields.decodeIfPresent(Point.self, forKey: .point)
        crossing = try fields.decodeIfPresent(AnswerEdge.Crossing.self, forKey: .crossing)
        spot = try fields.decodeIfPresent(Spot.self, forKey: .spot)
        path = try fields.decodeIfPresent(String.self, forKey: .path)
        attachment = try fields.decodeIfPresent(String.self, forKey: .attachment)
        made = try fields.decodeIfPresent(MadeVersion.self, forKey: .made)
        if told != nil, line.allSatisfy(\.isWhitespace) {
            throw DecodingError.dataCorruptedError(forKey: .line, in: fields, debugDescription: "What the agent was told has no line the user can see.")
        }
    }

    public static func made(_ version: FaceMakeVersion) -> InHand {
        made(version.reference, version: version.version, line: version.title, kind: version.kind == "image" || version.type == "svg" ? .picture : .file)
    }

    public static func made(_ reference: String, version: String, line: String, kind: Kind) -> InHand {
        InHand(kind, line: line, message: "", start: Place(block: reference + "/" + version), page: madePage)
    }

    public func pointing(at point: Point?) -> InHand {
        guard let point else { return self }
        var held = self
        held.point = point
        held.line = point.line
        return held
    }

    public func pointing(at spot: Spot?) -> InHand {
        guard let spot else { return self }
        var held = self
        held.spot = spot
        let time = spot.at.flatMap { Int(exactly: $0.rounded(.down)) }.map { unsafe String(format: "%ld:%02ld", $0 / 60, $0 % 60) }
        if let time, let piece = madePiece { held.line = "Cut \(piece.version) · " + time }
        else { held.line = "A part of " + line + (time.map { ", at " + $0 } ?? "") }
        return held
    }

    private static let sharedFrom = Source(app: "another app on the \(PhoneDevice.name)")

    public static func handedFromPhone(_ words: String) -> InHand {
        InHand(.words, line: Self.line(words), message: "", words: words, from: sharedFrom)
    }

    private static let sentKey = "inHand"

    public static func sent(in metadata: [String: String]) -> InHand? {
        metadata[sentKey].flatMap { try? JSONDecoder().decode(InHand.self, from: Data($0.utf8)) }
    }

    public func send(in metadata: inout [String: String]) throws {
        metadata[Self.sentKey] = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    private static let madePage = "make"

    public var madePiece: (reference: String, version: String)? {
        if let made { return (made.ref, String(made.version)) }
        guard page == Self.madePage, let parts = start?.block.split(separator: "/"), parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    public var drawingShowing: String? {
        let prefix = TranscriptBlockID.view("")
        guard kind == .view, point == nil, let block = start?.block, block.hasPrefix(prefix) else { return nil }
        return String(block.dropFirst(prefix.count))
    }

    public var drawingBlock: String? {
        (point?.showing ?? drawingShowing).map(TranscriptBlockID.view)
    }

    public var outside: Bool { from != nil || kind == .thing || kind == .alert }

    public var quoteLimit: Int { outside || crossing != nil ? Self.carryLimit : Self.wordsLimit }

    public var whereOutside: String {
        guard let from else { return kind == .alert ? "That was a notification." : "That was in another app." }
        return "That was in " + from.app + (from.window.map { ", in \u{201C}" + Self.line($0) + "\u{201D}." } ?? ".")
    }

    public var byName: Bool { kind != .words || outside }

    public var asked: String? {
        guard kind == .item, let start, let words else { return nil }
        return start.block + "\n" + words
    }

    public var shown: String {
        let short = Self.line(line)
        return kind == .words ? "\u{201C}" + short + "\u{201D}" : short
    }

    public var gone: InHand { InHand(.message, line: "What you pointed at is no longer here", message: message) }

    public static func line(_ text: String) -> String {
        let sample = text.prefix(lineLimit * 8)
        let read = sample.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard read.count > lineLimit else { return sample.endIndex != text.endIndex ? read + "…" : read }
        let head = read.prefix(lineLimit - 1)
        return TextBoundary.words(head).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }
}
