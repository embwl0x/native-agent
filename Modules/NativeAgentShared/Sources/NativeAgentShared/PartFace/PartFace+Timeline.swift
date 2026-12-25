import Foundation
// Blueprint: | `PartFace+Timeline.swift` | A timeline composition: events in the order given, each a time (an ISO 8601 instant drawn as a short time, or the agent's own words) and what happened, with an optional end that makes it a span (the same kind as its time, both ISO 8601 instants or both clock times such as 09:30, never before it, every span in one timeline of one kind; a bound end that breaks this dropped from its own event alone and named among the misses) and a tone (good, warn or bad), both ignored by an older renderer, the clock-time and instant reading the view shares, given or taken from one list in the view's reads (an element's missing key or wrong kind named with its row), which fields are stale, and its reading |

extension PartFace {
    public struct Timeline: Codable, Sendable, Equatable {
        public struct Event: Codable, Sendable, Equatable {
            public var time: String?
            public var words: String?
            public var end: String?
            public var tone: String?
            public var about: String?
            public var named: [Named]?

            public init(time: String? = nil, words: String? = nil, end: String? = nil, tone: String? = nil) {
                self.time = time; self.words = words; self.end = end; self.tone = tone
            }
        }

        public static let binds: Set<String> = ["time", "words", "end", "tone"]
        public static let needs: Set<String> = ["time", "words"]
        public static let fields: Set<String> = ["events", "bind"]
        public static let eventFields: Set<String> = ["time", "words", "end", "tone", "about"]
        public static let tones = ["good", "warn", "bad"]
        public static let eventLimit = 40
        public static let timeLimit = 40
        public static let wordLimit = 200
        public static let shape = "A timeline is {kind:\"timeline\", key, timeline:{events?:[{time, words, end?, tone?, about?}], "
            + "bind?:{time, words, end?, tone?}}}: at most "
            + "40 events in the order given, time an ISO 8601 instant (drawn as a short time) or words of at most 40 characters, words "
            + "what happened in at most 200, end when it stopped (the same kind as its time, both ISO 8601 instants or both clock times "
            + "such as 09:30, and not before it; every span in one timeline of one kind: the event is a span, drawn as a bar on one "
            + "shared scale), tone good, warn or bad for the "
            + "event's mark; the newest event is marked when every time is an instant or a clock time; or, in place of events, its "
            + "bind takes its events from one list with [], time and words "
            + "from that same list (bind:{time:\"reads.log.value.items[].at\", words:\"reads.log.value.items[].title\"}), its first 40 "
            + "elements. E.g. {kind:\"timeline\", "
            + "key:\"today\", timeline:{events:[{time:\"2026-12-10T09:00:00Z\", end:\"2026-12-10T09:40:00Z\", words:\"Backup\", tone:\"good\"}]}}."

        public var events: [Event]?
        public var bind: [String: String]?
        public var stale: [String: String]?

        public init(events: [Event]? = nil, bind: [String: String]? = nil, stale: [String: String]? = nil) {
            self.events = events; self.bind = bind; self.stale = stale
        }

        public static func clock(_ words: String) -> Double? {
            let parts = words.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
            guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 2 && $0.allSatisfy(\.isASCII) }),
                  parts.dropFirst().allSatisfy({ $0.count == 2 }), let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
            let second = parts.count == 3 ? Int(parts[2]) : 0
            guard let second, (0..<60).contains(second) else { return nil }
            return Double(hour * 3600 + minute * 60 + second)
        }

        public static func moment(_ words: String) -> (clock: Bool, seconds: Double)? {
            if let date = UserDisplayFormatters.parseISOTimestamp(words) { return (false, date.timeIntervalSince1970) }
            return clock(words).map { (true, $0) }
        }

        public static func spanFault(from time: String?, to end: String, kind: Bool? = nil) -> String? {
            guard let stop = moment(end) else { return "its end is no ISO 8601 instant or clock time such as 10:30" }
            guard let time, let start = moment(time) else { return "its time is no ISO 8601 instant or clock time, so it can have no end" }
            guard start.clock == stop.clock else {
                return "its end is " + (stop.clock ? "a clock time" : "an instant") + " where its time is " + (start.clock ? "a clock time" : "an instant")
            }
            guard stop.seconds >= start.seconds else { return "its end comes before its time" }
            if let kind, kind != stop.clock {
                return "its span is " + (stop.clock ? "in clock times" : "in instants") + " where this timeline's first span is "
                    + (kind ? "in clock times" : "in instants")
            }
            return nil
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
            var kind: Bool?
            for (index, given) in (binder.rows(bind, limit: Self.eventLimit) ?? []).enumerated() {
                binder.at(place + " row \(index + 1)")
                var event = Event()
                if let value = given["time"] {
                    event.time = Self.time(value)
                    if event.time == nil { binder.missed("time", bind["time"] ?? "", "the value there is no time or words") }
                }
                event.words = binder.words("words", bind["words"] ?? "", from: given["words"], limit: Self.wordLimit)
                if let value = given["end"] {
                    event.end = Self.time(value)
                    if event.end == nil { binder.missed("end", bind["end"] ?? "", "the value there is no time or words") }
                }
                if let end = event.end {
                    if let fault = Self.spanFault(from: event.time, to: end, kind: kind) {
                        binder.missed("end", bind["end"] ?? "", fault + ", so this event draws no span")
                        event.end = nil
                    } else {
                        kind = kind ?? Self.moment(end)?.clock
                    }
                }
                if let value = given["tone"] {
                    event.tone = value.stringValue.flatMap { Self.tones.contains($0) ? $0 : nil }
                    if event.tone == nil { binder.missed("tone", bind["tone"] ?? "", "the value there is not good, warn or bad") }
                }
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
            for event in events {
                lines.append("- " + (event.time ?? "no time") + (event.end.map { " to " + $0 } ?? "") + ": " + (event.words ?? "no words")
                    + (event.tone.map { " (" + $0 + ")" } ?? ""))
            }
            return lines
        }
    }
}
