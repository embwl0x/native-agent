import Foundation
// Blueprint: | `PartFace+Gauge.swift` | A gauge composition: a bounded value with its label, unit and range (its min 0 only when neither given nor bound, so a min that does not resolve leaves no range), its share of the range held to 0 through 1 and said plainly when the value falls outside it, its figures whole except one decimal under 10 when it carries one ("58%"), that one rounded figure also giving its share (found after scaling the range by its largest magnitude, so a range whose width overflows still places it), its optional warn and critical lines (lower is worse with low_is_bad; one outside a range its bound ends give is ignored and named among the binds that missed) and the level its exact value has passed (against the exact lines, so the state never comes from the rounding), the state word a gauge with a line or named zones says (its zone's given name, else Normal, Warning or Critical), its optional target within its range (a bound one outside it ignored and named), said exactly as given, its form (dial, ring or bar; an older renderer ignores it with zones and target and draws its dial), the fields it binds (value, min, max, target) and which are stale, and its reading |

extension PartFace {
    public struct Gauge: Codable, Sendable, Equatable {
        public static let binds: Set<String> = ["value", "min", "max", "target"]
        public static let fields: Set<String> = ["label", "value", "min", "max", "unit", "digits", "warn", "critical", "low_is_bad", "target",
                                                 "form", "zones", "bind"]
        public static let forms = ["dial", "ring", "bar"]
        public static let zoneNames = ["normal", "warn", "critical"]
        public static let zoneLimit = 24
        public static let zoneWords = ["normal": "Normal", "warn": "Warning", "critical": "Critical"]
        public static let shape = "A gauge is {kind:\"gauge\", key, gauge:{label?, value?, min?, max, unit?, digits?, warn?, critical?, "
            + "low_is_bad?, target?, form?, zones?, bind?:{value?, min?, max?, target?}}}: a number within its range, min (0 when left out) "
            + "below max, label and unit one line each, digits 0 to 6; form dial (the default, a three-quarter dial), ring (a full ring) "
            + "or bar (a bullet bar across the width); warn and critical are lines within its range, drawn as zones beside its track "
            + "(warn dashed, critical heavier and solid): at or past warn its value takes the warn ink, at or past critical the bad "
            + "ink (low_is_bad: true when lower is worse, so past means at or below, critical below warn), and a gauge with a line "
            + "says its state in a word under its figure, zones naming them ({normal?, warn?, critical?}, one line of at most "
            + "\(zoneLimit) characters each; Normal, Warning and Critical when left out); target is a line within its range drawn as a "
            + "marker across the track; it shows value or binds it, and gives max or binds it. E.g. {kind:\"gauge\", key:\"disk\", "
            + "gauge:{label:\"Disk used\", max:100, unit:\"%\", warn:80, critical:95, zones:{warn:\"Filling\", critical:\"Full\"}, "
            + "bind:{value:\"reads.disk.value.percent\"}}}."

        public enum Level: String, Sendable { case warn, critical }

        enum CodingKeys: String, CodingKey {
            case label, value, min, max, unit, digits, warn, critical, target, form, zones, bind, stale
            case lowIsBad = "low_is_bad"
        }

        public var label: String?
        public var value: Double?
        public var min: Double?
        public var max: Double?
        public var unit: String?
        public var digits: Int?
        public var warn: Double?
        public var critical: Double?
        public var lowIsBad: Bool?
        public var target: Double?
        public var form: String?
        public var zones: [String: String]?
        public var bind: [String: String]?
        public var stale: [String: String]?

        public init(label: String? = nil, value: Double? = nil, min: Double? = nil, max: Double? = nil, unit: String? = nil,
                    digits: Int? = nil, warn: Double? = nil, critical: Double? = nil, lowIsBad: Bool? = nil, target: Double? = nil,
                    form: String? = nil, zones: [String: String]? = nil, bind: [String: String]? = nil, stale: [String: String]? = nil) {
            self.label = label; self.value = value; self.min = min; self.max = max; self.unit = unit
            self.digits = digits; self.warn = warn; self.critical = critical; self.lowIsBad = lowIsBad; self.bind = bind; self.stale = stale
            self.target = target; self.form = form; self.zones = zones
        }

        public var low: Double? { min ?? (bind?["min"] == nil ? 0 : nil) }

        public var range: ClosedRange<Double>? {
            guard let low, let max, max > low else { return nil }
            return low...max
        }

        public var share: Double? {
            guard let value else { return nil }
            return place(rounded(value))
        }

        public func place(_ number: Double) -> Double? {
            guard let range, number.isFinite else { return nil }
            if number <= range.lowerBound { return 0 }
            if number >= range.upperBound { return 1 }
            let scale = Swift.max(abs(range.lowerBound), abs(range.upperBound))
            let low = range.lowerBound / scale, share = (number / scale - low) / (range.upperBound / scale - low)
            return share.isFinite ? Swift.min(1, Swift.max(0, share)) : nil
        }

        public var outside: String? {
            guard let value, let range else { return nil }
            if value > range.upperBound { return "above its range" }
            if value < range.lowerBound { return "below its range" }
            return nil
        }

        public var level: Level? {
            guard let value else { return nil }
            func past(_ line: Double?) -> Bool {
                guard let line, range?.contains(line) != false else { return false }
                return lowIsBad == true ? value <= line : value >= line
            }
            return past(critical) ? .critical : past(warn) ? .warn : nil
        }

        public var plainPercent: Bool { unit == "%" && range == 0...100 }

        public var lined: Bool {
            guard let range else { return false }
            return [warn, critical].contains { line in line.map { range.contains($0) } == true }
        }

        public var state: String? {
            guard value != nil, range != nil, lined || zones?.isEmpty == false else { return nil }
            let zone = level?.rawValue ?? "normal"
            return zones?[zone] ?? Self.zoneWords[zone]
        }

        public var aimed: Double? {
            guard let target, range?.contains(target) == true else { return nil }
            return target
        }

        private func places(_ number: Double) -> Int {
            abs(number) < 10 && (digits.map { $0 > 0 } ?? (number.rounded() != number)) ? 1 : 0
        }

        public func rounded(_ number: Double) -> Double {
            places(number) == 1 ? (number * 10).rounded() / 10 : number.rounded()
        }

        public func amount(_ number: Double) -> String {
            rounded(number).formatted(.number.precision(.fractionLength(places(number))))
        }

        public func words(_ number: Double) -> String { amount(number) + suffix }

        public func exact(_ number: Double) -> String { PartFace.amount(number) + suffix }

        private var suffix: String { unit.map { $0 == "%" ? $0 : " " + $0 } ?? "" }

        func bound(_ binder: inout Binder) -> Gauge {
            guard let bind, !bind.isEmpty else { return self }
            var drawn = self
            if let path = bind["value"] { drawn.value = binder.number("value", path) }
            if let path = bind["min"] { drawn.min = binder.number("min", path) }
            if let path = bind["max"] { drawn.max = binder.number("max", path) }
            if let path = bind["target"] { drawn.target = binder.number("target", path) }
            if let line = drawn.target, let range = drawn.range, !range.contains(line), let path = bind["target"] ?? bind["max"] ?? bind["min"] {
                binder.missed("target", path, "its target lies outside its range, so no marker is drawn")
                drawn.target = nil
            }
            if drawn.max != nil, drawn.low != nil, drawn.range == nil, bind["min"] != nil || bind["max"] != nil {
                binder.missed("range", [bind["min"], bind["max"]].compactMap { $0 }.joined(separator: ", "),
                              "its min is not below its max, so it shows no value")
            }
            if let range = drawn.range, bind["min"] != nil || bind["max"] != nil {
                let ends = [bind["min"], bind["max"]].compactMap { $0 }.joined(separator: ", ")
                if let line = drawn.warn, !range.contains(line) {
                    binder.missed("warn", ends, "its warn line lies outside the range its bound ends give, so it is ignored")
                    drawn.warn = nil
                }
                if let line = drawn.critical, !range.contains(line) {
                    binder.missed("critical", ends, "its critical line lies outside the range its bound ends give, so it is ignored")
                    drawn.critical = nil
                }
            }
            drawn.stale = binder.freshness()
            return drawn
        }

        public var reading: [String] {
            guard let range else { return ["Gauge · " + (label.map { $0 + ": " } ?? "") + "no range"] }
            let shown = value.map { self.words($0) } ?? "no value"
            let notes = [share.map { PartFace.figure(($0 * 100).rounded(), digits: 0) + "% of " + self.words(range.lowerBound) + " to "
                            + self.words(range.upperBound) }, outside, level.map { "past its " + $0.rawValue + " line" },
                         state.map { "state " + $0 }, aimed.map { "target " + self.exact($0) }, form.flatMap { $0 == "dial" ? nil : "drawn as a " + $0 },
                         PartFace.asOf(stale)].compactMap { $0 }
            return ["Gauge · " + (label.map { $0 + ": " } ?? "") + shown + (notes.isEmpty ? "" : " (" + notes.joined(separator: "; ") + ")")]
        }
    }
}
