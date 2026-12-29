import Foundation
// Blueprint: | `ZoneNow.swift` | The Mac’s name, what waits, when the pages went, which requests they answered and where the user reached by saved reply ID. |

public struct ZoneNow: Codable, Sendable, Equatable {
    public struct Waits: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case question, promise, result }

        public var kind: Kind
        public var place: String
        public var id: String
        public var since: Date?
        public var message: String?

        public init(_ kind: Kind, at place: String, _ id: String, since: Date?) {
            self.kind = kind
            self.place = place
            self.id = id
            self.since = since
        }
    }

    public var macName: String?
    public var readings: [String: ReplyReading]?
    public var waits: Waits?
    public var pages: Date?
    public var answered: [String: Date]

    public init(waits: Waits? = nil, pages: Date? = nil, answered: [String: Date] = [:]) {
        self.waits = waits
        self.pages = pages
        self.answered = answered
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        macName = c.known(.macName)
        readings = c.known(.readings)
        waits = c.known(.waits)
        pages = c.known(.pages)
        answered = c.known(.answered) ?? [:]
    }
}
