import Foundation
// Blueprint: | `PartFace+Timeline.swift` | A timeline composition: events in the order given, each a time (an ISO 8601 instant drawn as a short time, or the agent's own words) and what happened, given or taken from one list in the view's reads (an element's missing key or wrong kind named with its row), which fields are stale, and its reading |

extension PartFace {
    public struct Timeline: Codable, Sendable, Equatable {
        public struct Event: Codable, Sendable, Equatable {
            public var time: String?
            public var words: String?

            public init(time: String? = nil, words: String? = nil) { self.time = time; self.words = words }
        }

        public static let binds: Set<String> = ["time", "words"]
        public static let fields: Set<String> = ["events", "bind"]
        public static let eventFields: Set<String> = ["time", "words"]
        public static let eventLimit = 40
        public static let timeLimit = 40
        public static let wordLimit = 200
        public static let shape = "A timeline is {kind:\"timeline\", key, timeline:{events?:[{time, words}], bind?:{time, words}}}: at most "
            + "40 events in the order given, time an ISO 8601 instant (drawn as a short time) or words of at most 40 characters, words "
            + "what happened in at most 200; or, in place of events, its bind takes its events from one list with [], time and words "
            + "from that same list (bind:{time:\"reads.log.value.items[].at\", words:\"reads.log.value.items[].title\"}), its first 40 "
            + "elements. E.g. {kind:\"timeline\", "
            + "key:\"today\", timeline:{events:[{time:\"2026-12-10T09:00:00Z\", words:\"Backup finished\"}]}}."

        public var events: [Event]?
        public var bind: [String: String]?
        public var stale: [String: String]?

        public init(events: [Event]? = nil, bind: [String: String]? = nil, stale: [String: String]? = nil) {
            self.events = events; self.bind = bind; self.stale = stale
        }

        static func time(_ value: Value) -> String? {
            if let seconds = Binder.number(value), seconds > 1e9 {
                let date = Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds)
                return date.formatted(.iso8601)
            }
            return Binder.words(value, limit: timeLimit)
        }

        func bound(_ binder: inout Binder) -> Timeline {
            guard let bind, !bind.isEmpty else { return self }
            var drawn = self
            let place = binder.place
            var settled: [Event] = []
            for (index, given) in (binder.rows(bind, limit: Self.eventLimit) ?? []).enumerated() {
                binder.at(place + " row \(index + 1)")
                var event = Event()
                if let value = given["time"] {
                    event.time = Self.time(value)
                    if event.time == nil { binder.missed("time", bind["time"] ?? "", "the value there is no time or words") }
                }
                event.words = binder.words("words", bind["words"] ?? "", from: given["words"], limit: Self.wordLimit)
                settled.append(event)
            }
            binder.at(place)
            drawn.events = settled
            drawn.stale = binder.freshness()
            return drawn
        }

        public var reading: [String] {
            let events = self.events ?? []
            var lines = ["Timeline · " + (events.isEmpty ? "nothing yet" : events.count == 1 ? "1 event" : "\(events.count) events")
                + (PartFace.asOf(stale).map { " (" + $0 + ")" } ?? "")]
            for event in events { lines.append("- " + (event.time ?? "no time") + ": " + (event.words ?? "no words")) }
            return lines
        }
    }
}
