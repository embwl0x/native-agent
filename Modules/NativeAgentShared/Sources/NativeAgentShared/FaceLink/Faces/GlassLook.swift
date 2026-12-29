import Foundation
// Blueprint: | `GlassLook.swift` | `GlassLook`: the look of the HUD's glass the agent tunes, a tint (`#RRGGBB` or a tone token) and a clearness (how much desktop shows through, 0 solid to 0.7 clear), HUD-wide as the standing preference (`nativeagent.hudGlass`, none meaning today's black at 0.33) or one pane's own over it, field by field; the words' own dark edge (`edge`: today's halo up to today's clearness, deepening and widening with it past that); and the ground drawn from it (`Drawn`), kept legible by construction: over a white desktop under the whole stack words can sit on (the pane's ground and brightest sheen, a nested surface's ground and sheen, the hover wash), the ink judged against its own edge over it, the clearness capped and then the tint darkened, its hue kept, until the white words and the secondary words both read at 4.5:1, the floor for text up to 17 points, with the bare stack's contrasts, the edged ones and the solid ground's under Reduce Transparency measured and said, as the window drew it or as saved |

public struct GlassLook: Codable, Sendable, Equatable {
    public static let key = "nativeagent.hudGlass"
    public static let standardWord = "default"
    public static let coat: Double = 0.67
    public static let sheenPeak: Double = 0.14
    public static let secondaryInk: Double = 0.9
    public static let primaryFloor: Double = 4.5
    public static let secondaryFloor: Double = primaryFloor
    public static let mostClear: Double = 0.7
    public static let halo: Double = 0.5
    public static let haloRadius: Double = 1
    public static let haloMost: Double = 0.9
    public static let haloRadiusMost: Double = 2
    public static let edgeReach: Double = 0.5
    public static let nestedCoat: Double = 0.06
    public static let wash: Double = 0.14
    public static let solidFloor: Double = 0.07
    public static let tokens: [String: Int] = ["accent": 0x0A84FF, "good": 0x30D158, "warn": 0xFF9F0A, "bad": 0xFF453A]
    public static let teaching = "glass is {tint?, clearness?} or \"default\": tint is #RRGGBB or accent, good, warn or bad; clearness is "
        + "0 (solid) to 0.7 (clear), today's glass black at 0.33. A field left out is the HUD's."

    public var tint: String?
    public var clearness: Double?

    public init(tint: String? = nil, clearness: Double? = nil) {
        self.tint = tint
        self.clearness = clearness
    }

    public static func refusal(tint: String?, clearness: Double?) -> String? {
        if let tint, rgb(tint) == nil { return "tint \(tint) is no colour I draw. " + teaching }
        if let clearness, !(0...mostClear).contains(clearness) { return "clearness \(clearness) is outside 0 to 0.7. " + teaching }
        return nil
    }

    public var isEmpty: Bool { tint == nil && clearness == nil }

    public func over(_ base: GlassLook?) -> GlassLook {
        GlassLook(tint: tint ?? base?.tint, clearness: clearness ?? base?.clearness)
    }

    public var stored: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? Self.standardWord
    }

    public init?(stored: String) {
        guard stored != Self.standardWord, let data = stored.data(using: .utf8),
              let look = try? JSONDecoder().decode(GlassLook.self, from: data), !look.isEmpty,
              Self.refusal(tint: look.tint, clearness: look.clearness) == nil else { return nil }
        self = look
    }

    public static var standing: GlassLook? {
        UserDefaults.standard.string(forKey: key).flatMap(GlassLook.init(stored:))
    }

    public struct Drawn: Equatable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double
        public let clearness: Double
        public let primary: Double
        public let secondary: Double
        public let edgedPrimary: Double
        public let edgedSecondary: Double
        public let solidPrimary: Double
        public let edge: Double
        public let edgeRadius: Double
        public let darkened: Bool
        public let cleared: Bool

        public var edgeCarries: Bool { primary < GlassLook.primaryFloor || secondary < GlassLook.secondaryFloor }

        public var hex: String {
            "#" + [red, green, blue].map { unsafe String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        }
    }

    public var drawn: Drawn {
        let asked = Self.rgb(tint ?? "") ?? RGB(red: 0, green: 0, blue: 0)
        let wanted = min(max(clearness ?? 1 - Self.coat, 0), Self.mostClear)
        let black = RGB(red: 0, green: 0, blue: 0)
        let clear = Self.reads(black, wanted) ? wanted : Self.most(below: wanted) { Self.reads(black, $0) }
        let depth = Self.reads(asked, clear) ? 1 : Self.most(below: 1) { Self.reads(asked.scaled($0), clear) }
        let ground = asked.scaled(depth)
        let worst = Self.worst(ground, clear)
        let edged = Self.edged(worst, clear)
        let edge = Self.edge(clear)
        let solid = Self.edged(Self.stack(ground.map { Self.solidFloor + (1 - Self.solidFloor) * $0 }, 0, sheen: false), clear)
        return Drawn(red: ground.red, green: ground.green, blue: ground.blue, clearness: clear,
                     primary: Self.contrast(1, on: worst), secondary: Self.contrast(Self.secondaryInk, on: worst),
                     edgedPrimary: Self.contrast(1, on: edged), edgedSecondary: Self.contrast(Self.secondaryInk, on: edged),
                     solidPrimary: Self.contrast(1, on: solid),
                     edge: edge.opacity, edgeRadius: edge.radius, darkened: depth < 1, cleared: clear < wanted)
    }

    public static func edge(_ clearness: Double) -> (opacity: Double, radius: Double) {
        let standard = 1 - coat
        guard clearness > standard else { return (halo, haloRadius) }
        let deep = min((clearness - standard) / (mostClear - standard), 1)
        return (halo + (haloMost - halo) * deep, haloRadius + (haloRadiusMost - haloRadius) * deep)
    }

    public static func said(_ look: GlassLook?, solid: Bool = false) -> String {
        let shown = look?.drawn ?? GlassLook().drawn
        let ratio = { (value: Double) in unsafe String(format: "%.1f:1", (value * 10).rounded(.down) / 10) }
        let amount = { (value: Double) in unsafe String(format: "%.2f", value) }
        var words = (look == nil ? "today's default, " : "") + "tint \(shown.hex) at clearness \(amount(shown.clearness))"
        if solid {
            return words + ", drawn solid because Reduce Transparency is on: its words read \(ratio(shown.solidPrimary)) against their edge"
        }
        words += "; over a white desktop, where words sit on a nested surface under its hover wash and the brightest sheens, "
            + "the bare glass gives its words \(ratio(shown.primary)) and its secondary words "
            + "\(ratio(shown.secondary)), and against their own dark edge (\(amount(shown.edge)) deep, \(amount(shown.edgeRadius)) pt) "
            + "\(ratio(shown.edgedPrimary)) and \(ratio(shown.edgedSecondary))"
            + (shown.edgeCarries ? "; past 4.5:1 the edge is what carries them, so for a pane of tables or paragraphs choose a "
                + "more solid glass" : "")
        if let look, shown.darkened || shown.cleared {
            let asked = [look.tint.map { "tint \($0)" }, look.clearness.map { "clearness \(amount($0))" }].compactMap { $0 }
            let changes = [shown.darkened ? "darker" : nil, shown.cleared ? "less clear" : nil].compactMap { $0 }.joined(separator: " and ")
            words += " (asked: " + asked.joined(separator: ", ") + "; drawn " + changes + " so the words and the secondary words keep "
                + "4.5:1 against their edge)"
        }
        return words
    }

    struct RGB: Equatable {
        let red: Double
        let green: Double
        let blue: Double

        func scaled(_ amount: Double) -> RGB { RGB(red: red * amount, green: green * amount, blue: blue * amount) }
        func map(_ change: (Double) -> Double) -> RGB { RGB(red: change(red), green: change(green), blue: change(blue)) }

        var luminance: Double {
            let linear = { (value: Double) in value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    static func rgb(_ tint: String) -> RGB? {
        let word = tint.trimmingCharacters(in: .whitespaces).lowercased()
        let value: Int
        if let token = tokens[word] { value = token }
        else if word.hasPrefix("#"), word.count == 7, let parsed = Int(word.dropFirst(), radix: 16) { value = parsed }
        else { return nil }
        return RGB(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    static func worst(_ ground: RGB, _ clear: Double) -> RGB {
        stack(ground, clear, sheen: true)
    }

    static func stack(_ ground: RGB, _ clear: Double, sheen: Bool) -> RGB {
        let lit = { (value: Double) in sheenPeak + (1 - sheenPeak) * value }
        let through = { (value: Double) in (1 - clear) * value + clear }
        let pane = ground.map { sheen ? lit(through($0)) : through($0) }
        let nested = RGB(red: (1 - nestedCoat) * pane.red + nestedCoat * ground.red, green: (1 - nestedCoat) * pane.green + nestedCoat * ground.green,
                         blue: (1 - nestedCoat) * pane.blue + nestedCoat * ground.blue)
        return nested.map { wash + (1 - wash) * lit($0) }
    }

    static func contrast(_ ink: Double, on ground: RGB) -> Double {
        let text = ground.map { ink + (1 - ink) * $0 }
        return (text.luminance + 0.05) / (ground.luminance + 0.05)
    }

    static func edged(_ worst: RGB, _ clear: Double) -> RGB {
        let cover = edge(clear).opacity * edgeReach
        return worst.map { (1 - cover) * $0 }
    }

    static func reads(_ ground: RGB, _ clear: Double) -> Bool {
        let seen = Self.edged(Self.worst(ground, clear), clear)
        return contrast(1, on: seen) >= primaryFloor && contrast(secondaryInk, on: seen) >= secondaryFloor
    }

    static func most(below top: Double, _ passes: (Double) -> Bool) -> Double {
        var low = 0.0, high = top
        for _ in 0..<32 {
            let middle = (low + high) / 2
            if passes(middle) { low = middle } else { high = middle }
        }
        return low
    }
}
