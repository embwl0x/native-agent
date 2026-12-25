import Foundation
// Blueprint: | `PartFace+Canvas.swift` | A canvas block's logical space and the items drawn on it in order (rect, ellipse, line, path of lines and curves, arc, text, symbol, image, group), its colours (the surface's levels, the status words, the drawn family's named inks grid, rule, track, calm, attention and series1 to series12, or hex), limits, its stretch line (given more room than its width, each top-level item's x at or right of it moves with the trailing edge, so a box that crosses it widens), its flow (a text with lines above 1 broken into the lines it takes at any depth, every top-level item below a top-level one moving down by the lines it added and the canvas growing by them) and its reading: one entry per item, a group's words within its entry, then each paragraph's text in full |

extension PartFace {
    public struct Canvas: Codable, Sendable, Equatable {
        public enum Paint: Sendable, Equatable {
            case token(String)
            case rgba(Double, Double, Double, Double)

            public static let tokens = ["primary", "secondary", "tertiary", "accent", "good", "warn", "bad", "calm", "attention", "grid", "rule",
                                        "track"] + (1...12).map { "series\($0)" }

            public init?(_ words: String) {
                if Self.tokens.contains(words) { self = .token(words); return }
                let hex = words.dropFirst()
                guard words.first == "#", hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit),
                      let value = UInt64(hex, radix: 16) else { return nil }
                let full = hex.count == 6 ? value << 8 | 0xFF : value
                func channel(_ shift: UInt64) -> Double { Double((full >> shift) & 0xFF) / 255 }
                self = .rgba(channel(24), channel(16), channel(8), channel(0))
            }
        }

        public struct Item: Codable, Sendable, Equatable {
            public var kind: String
            public var x: Double?
            public var y: Double?
            public var w: Double?
            public var h: Double?
            public var x1: Double?
            public var y1: Double?
            public var x2: Double?
            public var y2: Double?
            public var r: Double?
            public var cx: Double?
            public var cy: Double?
            public var from: Double?
            public var to: Double?
            public var points: [[Double]]?
            public var closed: Bool?
            public var smooth: Bool?
            public var round: Bool?
            public var fill: Ink?
            public var stroke: Ink?
            public var color: Ink?
            public var line: Double?
            public var text: String?
            public var size: Double?
            public var weight: String?
            public var anchor: String?
            public var name: String?
            public var label: String?
            public var opacity: Double?
            public var id: String?
            public var ask: PartFace.Ask?
            public var about: String?
            public var named: [PartFace.Named]?
            public var handle: PartFace.Handle?
            public var items: [Item]?
            public var scale: Double?
            public var rotate: Double?
            public var clip: Clip?
            public var motion: Motion?
            public var glow: Glow?
            public var shadow: Shadow?
            public var blur: Double?
            public var dash: [Double]?
            public var blend: String?
            public var mono: Bool?
            public var design: String?
            public var tracking: Double?
            public var width: Double?
            public var fit: String?
            public var lines: Int?
            public var src: String?
            public var seen: PartFace.Seen?
            public var leading: Double?

            var words: [String] {
                var words: [String] = []
                if kind == "text", let text, !text.isEmpty { words.append(text) }
                if let label, !label.isEmpty, label != words.last { words.append(label) }
                if kind == "image", words.isEmpty { words.append("image " + (seen?.name ?? src ?? "")) }
                return words
            }

            var said: String? {
                let named = label.flatMap { $0.isEmpty ? nil : " \u{201C}\($0)\u{201D}" } ?? ""
                switch kind {
                case "text": return "text" + named + ": " + (text ?? "")
                case "arc": return "arc" + named + " " + PartFace.amount(from ?? 0) + "\u{2192}" + PartFace.amount(to ?? 0) + "\u{00B0}"
                case "image": return "image" + named + ": " + (seen?.said ?? src.map { "\($0), not admitted here" } ?? "no source")
                default: return named.isEmpty ? nil : kind + named
                }
            }

            var told: String {
                guard kind == "group" else { return saying ?? kind }
                let inner = (items ?? []).compactMap { $0.kind == "group" ? $0.told : $0.saying }
                guard !inner.isEmpty else { return saying ?? "group of \(items?.count ?? 0)" }
                return (saying ?? "group") + " (" + inner.joined(separator: ", ") + ")"
            }

            mutating func breaks(into lines: [String]) {
                let words = lines.joined(separator: "\n")
                named = PartFace.Named.carried(named, "text", from: text ?? "", to: words)
                text = words
            }

            func wrapped(_ wrap: Wrap) -> Item {
                var item = self
                if let split = wrap(self) { item.breaks(into: split.lines) }
                item.items = items?.map { $0.wrapped(wrap) }
                return item
            }
        }

        public static let fields: [String: (needs: [String], may: [String])] = [
            "rect": (["x", "y", "w", "h"], ["r", "fill", "stroke", "line"]),
            "ellipse": (["x", "y", "w", "h"], ["fill", "stroke", "line"]),
            "line": (["x1", "y1", "x2", "y2"], ["stroke", "line", "round"]),
            "path": (["points"], ["closed", "smooth", "fill", "stroke", "line", "round"]),
            "arc": (["cx", "cy", "r", "from", "to"], ["stroke", "line", "round"]),
            "text": (["x", "y", "text"], ["size", "weight", "anchor", "color"]),
            "symbol": (["x", "y", "size", "name"], ["color"]),
            "image": (["x", "y", "w", "h", "src"], ["r", "fit"]),
            "group": (["items"], ["x", "y", "scale", "rotate", "clip"]),
        ]
        public static let kinds = fields.keys.sorted()
        public static let shared = ["kind", "label", "opacity", "ask", "about", "handle"]
        public static let sides: ClosedRange<Double> = 1...4000
        public static let itemLimit = 400
        public static let pointLimit = 2...256
        public static let textLimit = 2000
        public static let readingLimit = 200
        public static let labelLimit = 120
        public static let nameLimit = 100
        public static let textSizes: ClosedRange<Double> = 8...96
        public static let symbolSizes: ClosedRange<Double> = 4...1000
        public static let lineLimit: Double = 1000
        public static let weights = ["light", "regular", "medium", "semibold", "bold", "heavy"]
        public static let anchors = ["start", "middle", "end"]
        public static let fits = ["truncate", "shrink"]
        public static let lineCounts = 1...40
        public static let leadings: ClosedRange<Double> = 0.8...3
        public static let shrinkFloor: Double = 9

        public let width: Double
        public let height: Double
        public let items: [Item]
        public var stretch: Double? = nil

        public func widened(to room: Double) -> Canvas {
            guard let stretch, room.isFinite, room > width + 0.5 else { return self }
            let extra = room - width
            func moved(_ x: Double) -> Double { x >= stretch ? x + extra : x }
            return Canvas(width: room, height: height, items: items.map { given in
                var item = given
                switch item.kind {
                case "line":
                    item.x1 = item.x1.map(moved); item.x2 = item.x2.map(moved)
                case "path":
                    item.points = item.points?.map { $0.enumerated().map { $0.offset % 2 == 0 ? moved($0.element) : $0.element } }
                case "arc":
                    item.cx = item.cx.map(moved)
                case "rect", "ellipse", "image":
                    if let x = item.x, let w = item.w { item.x = moved(x); item.w = moved(x + w) - moved(x) }
                case "text":
                    if let x = item.x, let w = item.width {
                        let lead = item.anchor == "middle" ? 0.5 : item.anchor == "end" ? 1.0 : 0
                        let left = moved(x - w * lead), right = moved(x + w * (1 - lead))
                        item.width = right - left
                        item.x = left + (right - left) * lead
                    } else { item.x = item.x.map(moved) }
                default:
                    item.x = item.x.map(moved)
                }
                return item
            }, stretch: stretch)
        }

        public typealias Wrap = (Item) -> (lines: [String], pitch: Double)?

        public func flowed(_ wrap: Wrap) -> Canvas {
            let breaks = items.map { item in item.y == nil ? nil : wrap(item) }
            let pushes = zip(items, breaks).compactMap { item, split in
                split.flatMap { split in item.y.map { (at: $0, by: Double(split.lines.count - 1) * split.pitch) } }
            }
            func below(_ y: Double) -> Double { pushes.filter { $0.at + 0.5 < y }.reduce(0) { $0 + $1.by } }
            let laid = zip(items, breaks).map { given, split -> Item in
                var item = given
                let ys = item.points?.flatMap { $0.enumerated().filter { $0.offset % 2 == 1 }.map { $0.element } }.min()
                let by = [item.y, item.y1, item.cy, ys].compactMap { $0 }.first.map(below) ?? 0
                if by != 0 {
                    item.y = item.y.map { $0 + by }; item.y1 = item.y1.map { $0 + by }; item.y2 = item.y2.map { $0 + by }
                    item.cy = item.cy.map { $0 + by }
                    item.points = item.points?.map { $0.enumerated().map { $0.offset % 2 == 1 ? $0.element + by : $0.element } }
                }
                if let split { item.breaks(into: split.lines) }
                item.items = item.items?.map { $0.wrapped(wrap) }
                return item
            }
            return Canvas(width: width, height: height + pushes.reduce(0) { $0 + $1.by }, items: laid, stretch: stretch)
        }

        var words: [String] { flat.flatMap(\.words) }

        func reading(limit: Int) -> [String] {
            let noun = items.count == 1 ? "item" : "items"
            var lines = ["Canvas \(PartFace.amount(width))×\(PartFace.amount(height)), \(items.count) \(noun)"]
            let words = items.map(\.told)
            guard !words.isEmpty else { return lines }
            var line = "- "
            var shown = 0
            for word in words {
                let piece = (shown == 0 ? "" : " · ") + PartFace.oneLine(word, limit: Self.readingLimit)
                let rest = words.count - shown - 1
                let tail = rest > 0 ? " · … \(rest) more" : ""
                guard shown == 0 || line.count + piece.count + tail.count <= limit else { break }
                line += piece
                shown += 1
            }
            if shown < words.count { line += " · … \(words.count - shown) more" }
            lines.append(line)
            for item in flat where item.paragraph {
                lines.append("Text in full" + (item.label.map { " \u{201C}" + $0 + "\u{201D}" } ?? "") + ":")
                lines.append(contentsOf: (item.text ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init))
            }
            return lines
        }
    }
}
