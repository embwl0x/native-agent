import Foundation
// Blueprint: | `PartFace+Chart.swift` | A chart block's mark (line, bar, area, point, a sector's parts of a whole or a cell grid's rows), axis labels, series of points (given, or bound to one list of its reads, x counting the elements only when it is not bound, a bound point whose x misses or is not the chart's one axis kind (the given points' kind, else its references' x kind) left out and named with its row; its x numeric when every point's x is a number, or with no points every reference's x), how several bar or area series stack, its grid, legend and tick hints, its reference lines (a numeric line may hold a slider by row id) and bands, the stale freshness its binds took, and its reading as a compact table, a sector's parts with their shares and total, with each reference named and its staleness said; what newer renderers draw and older ones ignore as unknown keys: a point's uncertainty band (`[x, y, low, high]`, both or neither, low at most high, bindable as low and high, a bound row whose low lies above its high drawing no band there and named among the misses, one whose low or high misses (named by the bind) none either), a series' palette ink (1 to 12), the one highlighted series, a link name shared by charts whose pointed x moves together, small multiples (line and point charts only, since an older renderer stacks bar and area series it would draw together), a callout at a point (`at`) and a shaded x range (`span`) among its references |

extension PartFace {
    public struct Chart: Codable, Sendable, Equatable {
        public enum X: Codable, Sendable, Hashable {
            case number(Double), label(String)

            public init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let number = try? container.decode(Double.self) { self = .number(number) }
                else { self = .label(try container.decode(String.self)) }
            }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .number(let number): try container.encode(number)
                case .label(let label): try container.encode(label)
                }
            }

            public var numeric: Double? {
                if case .number(let number) = self { number } else { nil }
            }

            public var words: String {
                switch self {
                case .number(let number): PartFace.amount(number)
                case .label(let label): label
                }
            }
        }

        public struct Point: Codable, Sendable, Equatable {
            public let x: X
            public let y: Double
            public let low: Double?
            public let high: Double?
            public init(x: X, y: Double, low: Double? = nil, high: Double? = nil) {
                self.x = x; self.y = y
                (self.low, self.high) = low != nil && high != nil ? (low, high) : (nil, nil)
            }

            public init(from decoder: any Decoder) throws {
                var pair = try decoder.unkeyedContainer()
                x = try pair.decode(X.self)
                y = try pair.decode(Double.self)
                let low = try pair.isAtEnd ? nil : pair.decodeIfPresent(Double.self)
                let high = try pair.isAtEnd ? nil : pair.decodeIfPresent(Double.self)
                (self.low, self.high) = low != nil && high != nil ? (low, high) : (nil, nil)
            }

            public func encode(to encoder: any Encoder) throws {
                var pair = encoder.unkeyedContainer()
                try pair.encode(x)
                try pair.encode(y)
                if let low, let high {
                    try pair.encode(low)
                    try pair.encode(high)
                }
            }

            var words: String {
                let band = low.flatMap { low in high.map { ", " + PartFace.amount(low) + "\u{2013}" + PartFace.amount($0) } } ?? ""
                return "(" + x.words + ", " + PartFace.amount(y) + band + ")"
            }
        }

        public struct Series: Codable, Sendable, Equatable {
            public let name: String
            public let points: [Point]
            public let bind: [String: String]?
            public let ink: Int?
            public let about: About?
            public init(name: String, points: [Point], bind: [String: String]? = nil, ink: Int? = nil, about: About? = nil) {
                self.name = name; self.points = points; self.bind = bind; self.ink = ink; self.about = about
            }

            public enum About: Codable, Sendable, Equatable {
                case whole(String)
                case points([String: X])

                public init(from decoder: any Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let name = try? container.decode(String.self) { self = .whole(name) }
                    else { self = .points(try container.decode([String: X].self)) }
                }

                public func encode(to encoder: any Encoder) throws {
                    var container = encoder.singleValueContainer()
                    switch self {
                    case .whole(let name): try container.encode(name)
                    case .points(let points): try container.encode(points)
                    }
                }
            }

            var abouts: [String] {
                switch about {
                case .whole(let name)?: return [name]
                case .points(let named)?:
                    let drawn = Set(points.map(\.x))
                    return named.filter { drawn.contains($0.value) }.keys.sorted()
                case nil: return []
                }
            }

            private enum CodingKeys: String, CodingKey { case name, points, bind, ink, about }

            public init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                name = try fields.decode(String.self, forKey: .name)
                points = try fields.decodeIfPresent([Point].self, forKey: .points) ?? []
                bind = try fields.decodeIfPresent([String: String].self, forKey: .bind)
                ink = try fields.decodeIfPresent(Int.self, forKey: .ink)
                about = try fields.decodeIfPresent(About.self, forKey: .about)
            }
        }

        public struct Ticks: Codable, Sendable, Equatable {
            public let x: Int?
            public let y: Int?
        }

        public struct Reference: Codable, Sendable, Equatable {
            public var x: X?
            public var y: Double?
            public var control: String?
            public var grip: Handle.Grip?

            func placed(_ value: Double) -> Self {
                var rule = self
                if y != nil { rule.y = value }
                else if x?.numeric != nil { rule.x = .number(value) }
                return rule
            }

            public let from: Double?
            public let to: Double?
            public let at: Point?
            public let span: [X]?
            public let label: String?
            public let tone: String?
            public let about: String?

            public init(x: X? = nil, y: Double? = nil, from: Double? = nil, to: Double? = nil, at: Point? = nil, span: [X]? = nil,
                        label: String? = nil, tone: String? = nil, about: String? = nil) {
                self.x = x; self.y = y; self.from = from; self.to = to; self.at = at; self.span = span; self.label = label; self.tone = tone
                self.about = about
            }

            var said: String {
                let named = label.map { " \u{201C}\($0)\u{201D}" } ?? ""
                if let at { return "note" + named + " at " + at.words }
                if let span, span.count == 2 { return "range" + named + " from x " + span[0].words + " to " + span[1].words }
                if let y { return "line" + named + " at y " + PartFace.amount(y) }
                if let from, let to { return "band" + named + " from y " + PartFace.amount(from) + " to " + PartFace.amount(to) }
                return "line" + named + " at x " + (x?.words ?? "")
            }
        }

        public static let marks = ["line", "bar", "area", "point", "sector", "cell"]
        public static let stacks = ["stacked", "grouped", "normalized"]
        public static let partLimit = 12
        public static let seriesLimit = 8
        public static let pointLimit = 512
        public static let wordLimit = 80
        public static let referenceLimit = 6
        public static let tickCounts = 2...12
        public static let tones = ["secondary", "accent", "good", "warn", "bad"]
        public static let inks = 1...12
        public static let linkLimit = 40
        public static let banded = ["line", "area", "point"]
        public static let multiplied = ["line", "point"]

        public let mark: String
        public let x: String?
        public let y: String?
        public let series: [Series]
        public let grid: Bool?
        public let legend: Bool?
        public let ticks: Ticks?
        public var references: [Reference]?
        public let stack: String?
        public let highlight: String?
        public let link: String?
        public let multiples: Bool?
        public var stale: [String: String]? = nil
        public init(mark: String, x: String? = nil, y: String? = nil, series: [Series], grid: Bool? = nil, legend: Bool? = nil,
                    ticks: Ticks? = nil, references: [Reference]? = nil, stack: String? = nil, highlight: String? = nil,
                    link: String? = nil, multiples: Bool? = nil) {
            self.mark = mark; self.x = x; self.y = y; self.series = series
            self.grid = grid; self.legend = legend; self.ticks = ticks; self.references = references; self.stack = stack
            self.highlight = highlight; self.link = link; self.multiples = multiples
        }

        private enum CodingKeys: String, CodingKey {
            case mark, x, y, series, grid, legend, ticks, stack, highlight, link, multiples, references = "marks", stale
        }

        var marked: [X] {
            (references ?? []).flatMap { reference -> [X] in [reference.x, reference.at?.x].compactMap { $0 } + (reference.span ?? []) }
        }

        var numeric: Bool {
            if series.allSatisfy({ $0.points.isEmpty }) { return marked.allSatisfy { $0.numeric != nil } }
            return series.allSatisfy { $0.points.allSatisfy { $0.x.numeric != nil } }
        }

        func bound(_ binder: inout Binder) -> Chart {
            guard series.contains(where: { $0.bind != nil }) else { return self }
            let place = binder.place
            var labelled = series.lazy.compactMap { $0.bind == nil ? $0.points.first.map { $0.x.numeric == nil } : nil }.first
                ?? marked.first.map { $0.numeric == nil }
            var drawn: [Series] = []
            for entry in series {
                guard let bind = entry.bind, let upPath = bind["y"] else { drawn.append(entry); continue }
                var points: [Point] = []
                let seriesPlace = place + " " + entry.name
                binder.at(seriesPlace)
                for (index, row) in (binder.rows(bind, limit: Self.pointLimit) ?? []).enumerated() {
                    binder.at(seriesPlace + " row \(index + 1)")
                    guard let up = binder.number("y", upPath, from: row["y"]) else { continue }
                    let across: X
                    if let acrossPath = bind["x"] {
                        guard let given = row["x"] else { continue }
                        guard let found = Binder.number(given).map(X.number) ?? Binder.words(given, limit: Self.wordLimit).map(X.label) else {
                            binder.missed("x", acrossPath, "the value there is no number or words")
                            continue
                        }
                        across = found
                    } else {
                        across = .number(Double(index + 1))
                    }
                    let words = across.numeric == nil
                    guard labelled.map({ $0 == words }) ?? true else {
                        binder.missed("x", bind["x"] ?? upPath, words ? "it is words where this chart's x is numbers"
                            : "it is a number where this chart's x is words; every x is a number or every x is words")
                        continue
                    }
                    labelled = words
                    var low = bind["low"].flatMap { binder.number("low", $0, from: row["low"]) }
                    var high = bind["high"].flatMap { binder.number("high", $0, from: row["high"]) }
                    if let below = low, let above = high, below > above {
                        binder.missed("low", bind["low"] ?? upPath, "its low lies above its high, so this point draws no band")
                        (low, high) = (nil, nil)
                    }
                    points.append(Point(x: across, y: up, low: low, high: high))
                }
                drawn.append(Series(name: entry.name, points: points, bind: bind, ink: entry.ink, about: entry.about))
            }
            binder.at(place)
            var chart = Chart(mark: mark, x: x, y: y, series: drawn, grid: grid, legend: legend, ticks: ticks, references: references,
                              stack: stack, highlight: highlight, link: link, multiples: multiples)
            chart.stale = binder.freshness()
            return chart
        }

        func reading(limit: Int) -> [String] {
            let kind = mark.prefix(1).uppercased() + String(mark.dropFirst()) + " chart"
            let total: Double = series.first?.points.reduce(0) { $0 + $1.y } ?? 0
            let parted = mark == "sector" && total > 0
            let heads: [String?] = [kind, x.map { "x: " + $0 }, y.map { "y: " + $0 }, parted ? "total " + PartFace.amount(total) : nil,
                                    multiples == true && Self.multiplied.contains(mark) && series.count > 1 ? "small multiples" : stack, highlight.map { "highlight " + $0 },
                                    link.map { "linked cursor " + $0 }, PartFace.asOf(stale)]
            var lines = [heads.compactMap { $0 }.joined(separator: " · ")]
            for entry in series {
                var line = "- " + entry.name + (entry.ink.map { " (ink \($0))" } ?? "") + ": "
                var shown = 0
                for point in entry.points {
                    let share = parted ? " " + String(Int((point.y / total * 100).rounded())) + "%" : ""
                    let words = (shown == 0 ? "" : ", ") + (parted ? "(" + point.x.words + ", " + PartFace.amount(point.y) + share + ")" : point.words)
                    let rest = entry.points.count - shown - 1
                    let tail = rest > 0 ? ", … \(rest) more" : ""
                    guard shown == 0 || line.count + words.count + tail.count <= limit else { break }
                    line += words
                    shown += 1
                }
                if shown < entry.points.count { line += ", … \(entry.points.count - shown) more" }
                lines.append(line)
            }
            if let references, !references.isEmpty {
                lines.append("- Reference " + references.map(\.said).joined(separator: " · "))
            }
            return lines
        }
    }
}
