import Foundation
// Blueprint: | `ZoneMessage.swift` | What a message's record says: the words as sent, the row the Mac saved, how far an answer has grown, how it ended and which file holds the whole of its words, when each step happened, and its files by their numbers, where one that was taken back leaves its number empty, and the phone it was said from, when the app said it |

public struct ZoneMessage: Codable, Sendable, Equatable {
    public enum During: String, Codable, Sendable { case waits, joins, beside }

    public struct Growing: Codable, Sendable, Equatable {
        public var line: String?
        public var kept: SpokenBoundary?
        public var invocation: String?
        public init(line: String? = nil, kept: SpokenBoundary? = nil, invocation: String? = nil) {
            self.invocation = invocation
            self.line = line
            self.kept = kept
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            line = c.known(.line)
            kept = c.known(.kept)
            invocation = c.known(.invocation)
        }
    }

    public struct Ending: Codable, Sendable, Equatable {
        public var state: String
        public var words: String
        public var needs: String?
        public var file: String?
        public init(state: String, words: String, needs: String? = nil, file: String? = nil) {
            self.state = state
            self.words = words
            self.needs = needs
            self.file = file
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = c.known(.state) ?? ""
            words = c.known(.words) ?? ""
            needs = c.known(.needs)
            file = c.known(.file)
        }
    }

    public struct Times: Codable, Sendable, Equatable {
        public var pressed: Date?
        public var saved: Date?
        public var taken: Date?
        public var firstWord: Date?
        public var finished: Date?
        public init(pressed: Date? = nil, saved: Date? = nil, taken: Date? = nil, firstWord: Date? = nil, finished: Date? = nil) {
            self.pressed = pressed
            self.saved = saved
            self.taken = taken
            self.firstWord = firstWord
            self.finished = finished
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pressed = c.known(.pressed)
            saved = c.known(.saved)
            taken = c.known(.taken)
            firstWord = c.known(.firstWord)
            finished = c.known(.finished)
        }
    }

    public struct File: Codable, Sendable, Equatable {
        public let attachment: String
        public let name: String
        public let bytes: Int
        public let sha256: String
        public init(attachment: String, name: String, bytes: Int, sha256: String) {
            self.attachment = attachment
            self.name = name
            self.bytes = bytes
            self.sha256 = sha256
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            attachment = c.known(.attachment) ?? ""
            name = c.known(.name) ?? ""
            bytes = c.known(.bytes) ?? 0
            sha256 = c.known(.sha256) ?? ""
        }

        public static let vacant = File(attachment: "", name: "", bytes: 0, sha256: "")
        public var isVacant: Bool { attachment.isEmpty }
    }

    public var sent: BridgeMessage?
    public var during: During?
    public var row: ChatMessageRecord?
    public var place: Double?
    public var follows: String?
    public var growing: Growing?
    public var ending: Ending?
    public var joined: String?
    public var withdrawn: Bool?
    public var files: [File]?
    public var device: ZoneDevice?
    public var times: Times

    public init(sent: BridgeMessage? = nil, during: During? = nil, row: ChatMessageRecord? = nil, place: Double? = nil,
                growing: Growing? = nil, ending: Ending? = nil, joined: String? = nil, files: [File]? = nil, device: ZoneDevice? = nil,
                times: Times = Times()) {
        self.sent = sent
        self.during = during
        self.row = row
        self.place = place
        self.growing = growing
        self.ending = ending
        self.joined = joined
        self.files = files
        self.device = device
        self.times = times
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sent = c.known(.sent, as: ZoneSent.self)?.message
        during = c.known(.during)
        row = c.known(.row, as: ZoneRow.self)?.row
        place = c.known(.place)
        follows = c.known(.follows)
        growing = c.known(.growing)
        ending = c.known(.ending)
        joined = c.known(.joined)
        withdrawn = c.known(.withdrawn)
        files = c.list(.files, of: File.self)?.map { $0 ?? .vacant }
        device = c.known(.device)
        times = c.known(.times) ?? Times()
    }

    public static let untaken: Double = 1e15

    private static func unplaced(_ pressed: Date?) -> Double {
        untaken + (pressed ?? .distantPast).timeIntervalSince1970
    }

    public var ordinal: Double { place ?? Self.unplaced(times.pressed) }

    struct Ordering: Decodable {
        let ordinal: Double
        private enum Time: CodingKey { case pressed }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: ZoneMessage.CodingKeys.self)
            if let place = fields.known(.place, as: Double.self) { ordinal = place }
            else {
                let times = try? fields.nestedContainer(keyedBy: Time.self, forKey: .times)
                ordinal = ZoneMessage.unplaced(times?.known(.pressed))
            }
        }
    }
}

public struct ZoneConversation: Codable, Sendable, Equatable {
    public var session: ChatSession
    public init(session: ChatSession) { self.session = session }

    public init(from decoder: Decoder) throws {
        session = try decoder.container(keyedBy: CodingKeys.self).decode(ZoneSession.self, forKey: .session).session
    }
}

public struct ZoneOrder: Codable, Sendable, Equatable {
    public var rows: [String]
    public var pinned: [String]
    public var anchor: ConversationAnchorPin?
    public init(rows: [String], pinned: [String], anchor: ConversationAnchorPin?) {
        self.rows = rows
        self.pinned = pinned
        self.anchor = anchor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = (c.list(.rows, of: String.self) ?? []).compactMap { $0 }
        pinned = (c.list(.pinned, of: String.self) ?? []).compactMap { $0 }
        anchor = c.known(.anchor)
    }
}

public struct ZoneNewest: Codable, Sendable, Equatable {
    public var session: String
    public var names: [String]
    public init(session: String, names: [String]) {
        self.session = session
        self.names = names
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = c.known(.session) ?? ""
        names = (c.list(.names, of: String.self) ?? []).compactMap { $0 }
    }
}

public struct ZoneDevice: Codable, Sendable, Equatable {
    public struct Drawn: Codable, Sendable, Equatable {
        public let message: String
        public let at: Date
        public let session: String?
        public let ended: Bool?
        public init(message: String, at: Date, session: String? = nil, ended: Bool? = nil) {
            self.message = message
            self.at = at
            self.session = session
            self.ended = ended
        }
        public var receipt: String { ended == true ? "end:" + (session ?? "") + ":" + message : message }
    }
    public struct Talk: Codable, Sendable, Equatable {
        public let message: String
        public let at: Date
        public let quiet: Bool
        public let ms: [String: Double]
        public init(message: String, at: Date, quiet: Bool, ms: [String: Double]) {
            self.message = message
            self.at = at
            self.quiet = quiet
            self.ms = ms
        }
    }
    public var id: String
    public var name: String
    public var looking: Bool
    public var presence: String
    public var drawn: [Drawn]
    public var speakingIn: String?
    public var talks: [Talk] = []
    public var senses: [PhoneSenseEvent] = []
    public var pagesAsked: Date?
    public var openingProviders: Bool?
    public var takenRequests: [String]?
    public init(id: String, name: String, looking: Bool, presence: String, drawn: [Drawn]) {
        self.id = id
        self.name = name
        self.looking = looking
        self.presence = presence
        self.drawn = drawn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.known(.id) ?? ""
        name = c.known(.name) ?? ""
        looking = c.known(.looking) ?? false
        presence = c.known(.presence) ?? ""
        drawn = (c.list(.drawn, of: Drawn.self) ?? []).compactMap { $0 }
        speakingIn = c.known(.speakingIn)
        talks = (c.list(.talks, of: Talk.self) ?? []).compactMap { $0 }
        senses = (c.list(.senses, of: PhoneSenseEvent.self) ?? []).compactMap { $0 }
        pagesAsked = c.known(.pagesAsked)
        openingProviders = c.known(.openingProviders)
        takenRequests = c.known(.takenRequests)
    }
}
