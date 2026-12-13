import Foundation
// Blueprint: | `PartFace+Chart.swift` | A chart block's mark (line, bar, area, point, a sector's parts of a whole or a cell grid's rows), axis labels, series of points (given, or bound to one list of its reads, x counting the elements only when it is not bound, a bound point whose x misses or is not the chart's one axis kind left out and named with its row), how several bar or area series stack, its grid, legend and tick hints, its reference lines and bands, the stale freshness its binds took, and its reading as a compact table, a sector's parts with their shares and total, with each reference named and its staleness said |

extension PartFace {
    public struct Chart: Codable, Sendable, Equatable {
        public enum X: Codable, Sendable, Equatable {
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
            public init(x: X, y: Double) { self.x = x; self.y = y }

            public init(from decoder: any Decoder) throws {
                var pair = try decoder.unkeyedContainer()
                x = try pair.decode(X.self)
                y = try pair.decode(Double.self)
            }

            public func encode(to encoder: any Encoder) throws {
                var pair = encoder.unkeyedContainer()
                try pair.encode(x)
                try pair.encode(y)
            }
        }

        public struct Series: Codable, Sendable, Equatable {
            public let name: String
            public let points: [Point]
            public let bind: [String: String]?
            public init(name: String, points: [Point], bind: [String: String]? = nil) { self.name = name; self.points = points; self.bind = bind }

            private enum CodingKeys: String, CodingKey { case name, points, bind }

            public init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                name = try fields.decode(String.self, forKey: .name)
                points = try fields.decodeIfPresent([Point].self, forKey: .points) ?? []
                bind = try fields.decodeIfPresent([String: String].self, forKey: .bind)
            }
        }

        public struct Ticks: Codable, Sendable, Equatable {
            public let x: Int?
            public let y: Int?
        }

        public struct Reference: Codable, Sendable, Equatable {
            public let x: X?
            public let y: Double?
            public let from: Double?
            public let to: Double?
            public let label: String?
            public let tone: String?

            var said: String {
                let named = label.map { " \u{201C}\($0)\u{201D}" } ?? ""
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

        public let mark: String
        public let x: String?
        public let y: String?
        public let series: [Series]
        public let grid: Bool?
        public let legend: Bool?
        public let ticks: Ticks?
        public let references: [Reference]?
        public let stack: String?
        public var stale: [String: String]? = nil
        public init(mark: String, x: String? = nil, y: String? = nil, series: [Series], grid: Bool? = nil, legend: Bool? = nil,
                    ticks: Ticks? = nil, references: [Reference]? = nil, stack: String? = nil) {
            self.mark = mark; self.x = x; self.y = y; self.series = series
            self.grid = grid; self.legend = legend; self.ticks = ticks; self.references = references; self.stack = stack
        }

        private enum CodingKeys: String, CodingKey { case mark, x, y, series, grid, legend, ticks, stack, references = "marks", stale }

        func bound(_ binder: inout Binder) -> Chart {
            guard series.contains(where: { $0.bind != nil }) else { return self }
            let place = binder.place
            var labelled = series.lazy.compactMap { $0.bind == nil ? $0.points.first.map { $0.x.numeric == nil } : nil }.first
            var drawn: [Series] = []
            for entry in series {
                guard let bind = entry.bind, let upPath = bind["y"] else { drawn.append(entry); continue }
                var points: [Point] = []
                for (index, row) in (binder.rows(bind, limit: Self.pointLimit) ?? []).enumerated() {
                    binder.at(place + " " + entry.name + " row \(index + 1)")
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
                    points.append(Point(x: across, y: up))
                }
                drawn.append(Series(name: entry.name, points: points, bind: bind))
            }
            binder.at(place)
            var chart = Chart(mark: mark, x: x, y: y, series: drawn, grid: grid, legend: legend, ticks: ticks, references: references, stack: stack)
            chart.stale = binder.freshness()
            return chart
        }

        func reading(limit: Int) -> [String] {
            let kind = mark.prefix(1).uppercased() + String(mark.dropFirst()) + " chart"
            let total: Double = series.first?.points.reduce(0) { $0 + $1.y } ?? 0
            let parted = mark == "sector" && total > 0
            let heads: [String?] = [kind, x.map { "x: " + $0 }, y.map { "y: " + $0 }, parted ? "total " + PartFace.amount(total) : nil, stack, PartFace.asOf(stale)]
            var lines = [heads.compactMap { $0 }.joined(separator: " · ")]
            for entry in series {
                var line = "- " + entry.name + ": "
                var shown = 0
                for point in entry.points {
                    let share = parted ? " " + String(Int((point.y / total * 100).rounded())) + "%" : ""
                    let words = (shown == 0 ? "" : ", ") + "(" + point.x.words + ", " + PartFace.amount(point.y) + share + ")"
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
