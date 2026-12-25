import Foundation
// Blueprint: | `PartFace+CanvasCraft.swift` | A canvas item's craft: a paint that is a colour or a linear, radial or angular gradient, its glow, shadow, clip (which may fade) and motion (a named one or a drift between its drawn state and another), the fields each kind takes, and the flat order its reading follows, an asking item read as one that asks |

extension PartFace.Canvas {
    public enum Ink: Codable, Sendable, Equatable {
        case colour(String)
        case gradient(Gradient)

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let words = try? container.decode(String.self) { self = .colour(words) }
            else { self = .gradient(try container.decode(Gradient.self)) }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .colour(let words): try container.encode(words)
            case .gradient(let gradient): try container.encode(gradient)
            }
        }

        var words: String? { if case .colour(let words) = self { words } else { nil } }
    }

    public struct Gradient: Codable, Sendable, Equatable {
        public enum Form: String, Sendable, CaseIterable { case linear, radial, angular }

        public let form: Form
        public let colours: [String]
        public let stops: [Double]?
        public let opacities: [Double]?
        public let from: [Double]?
        public let to: [Double]?
        public let at: [Double]?
        public let r: Double?
        public let start: Double?

        private enum Keys: String, CodingKey { case linear, radial, angular, stops, opacities, from, to, at, r }

        private static func key(_ form: Form) -> Keys {
            switch form {
            case .linear: .linear
            case .radial: .radial
            case .angular: .angular
            }
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            guard let form = Form.allCases.first(where: { fields.contains(Self.key($0)) }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A gradient is linear, radial or angular."))
            }
            self.form = form
            colours = try fields.decode([String].self, forKey: Self.key(form))
            stops = try fields.decodeIfPresent([Double].self, forKey: .stops)
            opacities = try fields.decodeIfPresent([Double].self, forKey: .opacities)
            to = try fields.decodeIfPresent([Double].self, forKey: .to)
            at = try fields.decodeIfPresent([Double].self, forKey: .at)
            r = try fields.decodeIfPresent(Double.self, forKey: .r)
            if form == .angular {
                start = try fields.decodeIfPresent(Double.self, forKey: .from)
                from = nil
            } else {
                from = try fields.decodeIfPresent([Double].self, forKey: .from)
                start = nil
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(colours, forKey: Self.key(form))
            try fields.encodeIfPresent(stops, forKey: .stops)
            try fields.encodeIfPresent(opacities, forKey: .opacities)
            try fields.encodeIfPresent(to, forKey: .to)
            try fields.encodeIfPresent(at, forKey: .at)
            try fields.encodeIfPresent(r, forKey: .r)
            if form == .angular { try fields.encodeIfPresent(start, forKey: .from) }
            else { try fields.encodeIfPresent(from, forKey: .from) }
        }
    }

    public struct Glow: Codable, Sendable, Equatable {
        public var color: String?
        public var radius: Double
    }

    public struct Shadow: Codable, Sendable, Equatable {
        public var x: Double?
        public var y: Double?
        public var radius: Double
        public var color: String?
    }

    public struct Clip: Codable, Sendable, Equatable {
        public let kind: String
        public let x: Double
        public let y: Double
        public let w: Double
        public let h: Double
        public let r: Double?
        public let fade: Fade?
    }

    public struct Fade: Codable, Sendable, Equatable {
        public let from: [Double]
        public let to: [Double]
    }

    public struct Motion: Codable, Sendable, Equatable {
        public let kind: String
        public let period: Double?
        public let about: [Double]?
        public let low: Double?
        public let speed: Double?
        public let x: Double?
        public let y: Double?
        public let scale: Double?
        public let rotate: Double?
        public let opacity: Double?
        public let loop: Bool?

        var moves: Bool {
            guard kind == "drift" else { return true }
            let given: [String: Double?] = ["x": x, "y": y, "scale": scale, "rotate": rotate, "opacity": opacity]
            return given.contains { key, value in value.map { $0 != PartFace.Canvas.driftRest[key] } == true }
        }
    }

    public static let craft = ["id", "motion", "glow", "shadow", "blur", "blend"]
    public static let textCraft = ["mono", "design", "tracking", "width", "fit", "lines", "leading"]
    public static let motions: [String: (needs: [String], may: [String])] = [
        "spin": (["period"], ["about"]),
        "pulse": (["period"], ["low"]),
        "march": (["speed"], []),
        "sweep": (["period"], []),
        "drift": (["period"], ["x", "y", "scale", "rotate", "opacity", "loop"]),
    ]
    public static let driftReach: ClosedRange<Double> = -4000...4000
    public static let driftRest: [String: Double] = ["x": 0, "y": 0, "scale": 1, "rotate": 0, "opacity": 1]
    public static let gradientFields: [String: [String]] = [
        "linear": ["from", "to"],
        "radial": ["at", "r"],
        "angular": ["at", "from"],
    ]
    public static let blends = ["plus", "screen", "multiply"]
    public static let designs = ["default", "rounded", "mono", "serif"]
    public static let clipKinds = ["rect", "ellipse"]
    public static let depthLimit = 4
    public static let movingLimit = 24
    public static let idLimit = 40
    public static let stopLimit = 2...8
    public static let dashLimit = 1...8
    public static let periods: ClosedRange<Double> = 0.5...600
    public static let speeds: ClosedRange<Double> = -400...400
    public static let glowRadii: ClosedRange<Double> = 0...60
    public static let blurRadii: ClosedRange<Double> = 0...40
    public static let trackings: ClosedRange<Double> = -2...10
    public static let scales: ClosedRange<Double> = 0.05...20
    public static let offsetLimit: Double = 200

    public static func allowed(_ kind: String) -> [String] {
        guard let shape = fields[kind] else { return shared + craft }
        let stroked = shape.may.contains("line") ? ["dash"] : []
        return shared + craft + shape.needs + shape.may + stroked + (kind == "text" ? textCraft : [])
    }

    public var flat: [Item] { items.flatMap(\.flat) }

    func containsItem(where matches: (Item) -> Bool) -> Bool {
        func found(_ item: Item) -> Bool { matches(item) || item.items?.contains(where: found) == true }
        return items.contains(where: found)
    }

    func mapping(_ change: (Item) -> Item) -> Self {
        Self(width: width, height: height, items: items.map { $0.mapping(change) }, stretch: stretch)
    }
}

extension PartFace.Canvas.Item {
    public var flat: [Self] { [self] + (items ?? []).flatMap(\.flat) }

    fileprivate func mapping(_ change: (Self) -> Self) -> Self {
        var item = self
        item.items = items?.map { $0.mapping(change) }
        return change(item)
    }

    var moves: Bool { motion?.moves == true || (items ?? []).contains(where: \.moves) }
    var paragraph: Bool { kind == "text" && (lines ?? 1) > 1 }
    var saying: String? {
        let named: String? = motion == nil ? said : (said ?? kind) + " moving"
        guard let ask else { return handle?.grip.map { (named ?? kind) + " moves " + $0.row } ?? named }
        let quoted: String = asked.map { " \u{201C}" + $0 + "\u{201D}" } ?? ""
        let labelled: String = ask.label.map { ": " + $0 } ?? ""
        let held: String = ask.held.map { " (held: " + $0 + ")" } ?? ""
        let moved: String = handle?.grip.map { ", moves " + $0.row } ?? ""
        return (named ?? kind + quoted) + " asks" + labelled + held + moved
    }
}
