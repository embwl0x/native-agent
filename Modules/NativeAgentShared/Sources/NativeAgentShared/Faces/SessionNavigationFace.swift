import Foundation
// Blueprint: | `SessionNavigationFace.swift` | Session index readiness, navigation issues, recent arrivals and reading evidence by conversation and saved reply. |

public struct SessionNavigationFace: FaceValue {
    public let hasLoadedIndex: Bool
    public let issue: String?
    public let arrivals: [Arrival]?
    public let readings: [String: ReplyReading]?

    public struct Arrival: Codable, Sendable, Equatable {
        public let message: String
        public let session: String
        public let answers: Bool
        public let at: Date

        public init(message: String, session: String, answers: Bool, at: Date) {
            (self.message, self.session, self.answers, self.at) = (message, session, answers, at)
        }
    }

    public init(hasLoadedIndex: Bool, issue: String?, arrivals: [Arrival]? = nil, readings: [String: ReplyReading]? = nil) {
        self.readings = readings
        self.hasLoadedIndex = hasLoadedIndex; self.issue = issue; self.arrivals = arrivals
    }
}
