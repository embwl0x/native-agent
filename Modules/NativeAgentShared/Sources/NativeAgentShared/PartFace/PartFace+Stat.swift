import Foundation
// Blueprint: | `PartFace+Stat.swift` | A stat composition: one number or short value with its label, unit and optional signed change (a data size read in its largest sensible unit to three significant figures, its change kept in the unit and precision it was given), its tone (good, warn or bad, for the figure) and which way its change is better (up or down, judging the change good or bad), both ignored by an older renderer, its trace (given, bound to a list, or a bound value's own read's past), the fields it binds (value, delta, trace) and which of them are stale, and its reading |

extension PartFace {
    public struct Stat: Codable, Sendable, Equatable {
        public static let binds: Set<String> = ["value", "delta"]
        public static let fields: Set<String> = ["label", "value", "unit", "delta", "since", "digits", "trace", "tone", "better", "bind"]
        public static let tones = ["good", "warn", "bad"]
        public static let betters = ["up", "down"]
        public static let traceLimit = 120
        public static let valueLimit = 80
        public static let dataUnits = ["B", "KB", "MB", "GB", "TB", "PB"]
        public static let shape = "A stat is {kind:\"stat\", key, stat:{label?, value?, unit?, delta?, since?, digits?, trace?, tone?, better?, "
            + "bind?:{value?, delta?, trace?}}}: "
            + "one number or short value (at most \(valueLimit) characters) that leads, its label and unit (one line each), delta a signed change "
            + "as a number and since the words it is measured from, digits 0 to 6; a number in B, KB, MB, GB, TB or PB reads in its "
            + "largest sensible unit to three significant figures (1565 GB as 1.57 TB); tone good, warn or bad gives the figure that "
            + "state's ink, and better up or down says which way the delta is good, so a change that way wears the good ink and the "
            + "other way the bad; trace is the numbers drawn as a line beneath it, scaled to their own range (at most \(traceLimit), "
            + "oldest first, drawn once it holds three): a bound value traces its read's past by "
            + "itself, and bind.trace takes it from a list, such as reads.cpu.past[].value.percent; it shows value or binds it. E.g. "
            + "{kind:\"stat\", key:\"cpu\", stat:{label:\"CPU\", unit:\"%\", better:\"down\", bind:{value:\"reads.cpu.value.percent\"}}}."

        public var label: String?
        public var value: Value?
        public var unit: String?
        public var delta: Double?
        public var since: String?
        public var digits: Int?
        public var trace: [Double]?
        public var tone: String?
        public var better: String?
        public var bind: [String: String]?
        public var stale: [String: String]?

        public init(label: String? = nil, value: Value? = nil, unit: String? = nil, delta: Double? = nil, since: String? = nil,
                    digits: Int? = nil, trace: [Double]? = nil, tone: String? = nil, better: String? = nil, bind: [String: String]? = nil,
                    stale: [String: String]? = nil) {
            self.label = label; self.value = value; self.unit = unit; self.delta = delta; self.since = since
            self.digits = digits; self.trace = trace; self.tone = tone; self.better = better; self.bind = bind; self.stale = stale
        }

        private var magnitude: (scale: Double, unit: String)? {
            guard let unit, var step = Self.dataUnits.firstIndex(of: unit), var number = value?.doubleValue, number.isFinite else { return nil }
            var scale = 1.0
            while abs(number) >= 1000, step < Self.dataUnits.count - 1 { number /= 1000; scale *= 1000; step += 1 }
            return (scale, Self.dataUnits[step])
        }

        public var shownUnit: String? { magnitude?.unit ?? unit }

        public var figure: String? {
            guard let magnitude, let number = value?.doubleValue else { return PartFace.figure(value, digits: digits) }
            return (number / magnitude.scale).formatted(.number.precision(.significantDigits(1...3)))
        }

        public var change: String? {
            guard let delta, figure != nil else { return nil }
            return [PartFace.signed(delta, digits: digits) + (unit.map { " " + $0 } ?? ""), since].compactMap { $0 }.joined(separator: " ")
        }

        public var judged: String? {
            guard let delta, delta != 0, change != nil, let better, Self.betters.contains(better) else { return nil }
            return (delta > 0) == (better == "up") ? "good" : "bad"
        }

        func bound(_ binder: inout Binder) -> Stat {
            guard let bind, !bind.isEmpty else { return self }
            var drawn = self
            if let path = bind["value"] { drawn.value = binder.figure("value", path) }
            if let path = bind["delta"] { drawn.delta = binder.number("delta", path) }
            if let path = bind["trace"] {
                drawn.trace = binder.rows(["trace": path], limit: Self.traceLimit)?.compactMap { $0["trace"].flatMap { Binder.number($0) } }
            } else if trace == nil, let path = bind["value"], case .success(let parsed) = Binder.parse(path, list: false),
                      parsed.head.first == "value" {
                var past = binder
                drawn.trace = past.rows(["trace": (["reads", parsed.read, "past[]"] + parsed.head).joined(separator: ".")], limit: Self.traceLimit)?
                    .compactMap { $0["trace"].flatMap { Binder.number($0) } }
            }
            drawn.stale = binder.freshness()
            return drawn
        }

        public var reading: [String] {
            let shown = figure.map { $0 + (shownUnit.map { " " + $0 } ?? "") } ?? "no value"
            let traced = trace.flatMap { line in
                line.count >= 3 ? "(trace of \(line.count), " + PartFace.figure(line.min() ?? 0, digits: digits) + " to "
                    + PartFace.figure(line.max() ?? 0, digits: digits) + ")" : nil
            }
            let changed = change.map { "(" + $0 + (judged.map { $0 == "good" ? ", better" : ", worse" } ?? "") + ")" }
            let words = [tone.map { "(" + $0 + ")" }, changed, traced, PartFace.asOf(stale).map { "(" + $0 + ")" }].compactMap { $0 }
            return ["Stat · " + ([(label.map { $0 + ": " } ?? "") + shown] + words).joined(separator: " ")]
        }
    }
}
