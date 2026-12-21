import SwiftUI
// Blueprint: | `FaceInk.swift` | `FaceInk`: the one hand every drawn primitive shares, resolved from the door's inks, its named quiet ink and the contrast setting: the lead ink, the quiet ink every label, tick and secondary word wears at its full strength (the door's named quiet ink, else the secondary level), strokes drawn from the door's named quiet ink, else the primary ink, at fixed strengths raised under Increase Contrast (the rule a baseline, axis tick and reference line draws in at 45%, 75% raised; the rail a timeline runs on at 60%, 85% raised; the grid behind data at 13%, 30% raised; the track a meter or gauge runs in at 16%, 34% raised; the muted inks the series step back to beside a highlighted one, alternating 50% and 70% (62% and 82% raised) so neighbouring muted series part from each other and each keeps 3:1 or more on the light and dark card), the label plate, the status inks, the series hue by palette place, and the canvas's named family tokens (grid, rule, track, calm, attention, bad and series1 to series12) as those same inks; the family's measures (a 2-point data stroke, a 1.5-point fine stroke for rings, a half-point hairline, a 1-point rule, a 7-point dot, a 3-point mark corner and a 4-point label chip corner); and the two words it sets: a block's label (caption type, medium, quiet ink) and its plain words for nothing to show (detail type, quiet ink) |

struct FaceInk {
    static let stroke: CGFloat = 2
    static let fine: CGFloat = 1.5
    static let hairline: CGFloat = 0.5
    static let rule: CGFloat = 1
    static let dot: CGFloat = 7
    static let corner: CGFloat = 3
    static let chip: CGFloat = 4

    let inks: FaceStyle.Inks
    let named: Color?
    let raised: Bool

    init(_ style: FaceStyle, quiet: Color?, contrast: ColorSchemeContrast) {
        self.init(inks: style.inks, quiet: quiet, raised: contrast == .increased)
    }

    init(inks: FaceStyle.Inks, quiet: Color?, raised: Bool) {
        self.inks = inks
        named = quiet
        self.raised = raised
    }

    var lead: Color { inks.lead }
    var quiet: AnyShapeStyle { named.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary) }
    var quietColor: Color { named ?? .secondary }
    private var base: Color { named ?? .primary }
    var rule: Color { base.opacity(raised ? 0.75 : 0.45) }
    var rail: Color { base.opacity(raised ? 0.85 : 0.6) }
    var grid: Color { base.opacity(raised ? 0.3 : 0.13) }
    var track: Color { base.opacity(raised ? 0.34 : 0.16) }
    func muted(_ place: Int) -> Color { base.opacity(place % 2 == 0 ? (raised ? 0.62 : 0.5) : (raised ? 0.82 : 0.7)) }
    var plate: Color { inks.plate }

    func series(_ count: Int) -> [Color] { FaceTone.series(count, inks: inks) }

    func hue(_ place: Int) -> Color { inks.series[((place % inks.series.count) + inks.series.count) % inks.series.count] }

    func status(_ token: String?) -> Color? { FaceTone.status(token, inks: inks) }

    func token(_ word: String) -> Color? {
        switch word {
        case "grid": grid
        case "rule": rule
        case "track": track
        case "calm": inks.calm
        case "attention": inks.trouble
        case "bad": inks.bad
        default: word.hasPrefix("series") ? Int(word.dropFirst(6)).flatMap { (1...12).contains($0) ? hue($0 - 1) : nil } : nil
        }
    }

    func label(_ words: String, _ style: FaceStyle) -> Text {
        Text(words).font(style.caption.weight(.medium)).foregroundStyle(quiet)
    }

    func nothing(_ words: String, _ style: FaceStyle) -> Text {
        Text(words).font(style.detail).foregroundStyle(quiet)
    }
}
