import SwiftUI
// Blueprint: | `FaceTone.swift` | `FaceTone`: the shared drawing's one palette read through the door's inks: a row tone's ink (quiet ones the secondary level, attention the trouble ink, done the calm ink, failed the `bad` ink, live the door's live ink or else the foreground's full level, lit rather than coloured, never the accent or the teal), the status colour a drawing token wears (`good`, `warn` and `bad` only, so `accent` and every other token draws in the primary ink), the series hues (the inks' series, the public palette by default, repeating past its twelve) and the sequential ramp a cell grid shades by (the first series hue stepped in lightness from near the door's label plate (the ground it reads on) to full, mixed in a perceptual space so neighbouring values part by lightness rather than by see-through) |

enum FaceTone {
    static func color(_ tone: PartFace.Tone?, inks: FaceStyle.Inks = .system) -> Color {
        switch tone ?? .plain {
        case .plain, .quiet: .secondary
        case .attention: inks.trouble
        case .failed: inks.bad
        case .done: inks.calm
        case .live: inks.live ?? inks.lead
        }
    }

    static func ink(_ tone: PartFace.Tone?, inks: FaceStyle.Inks = .system) -> AnyShapeStyle {
        switch tone ?? .plain {
        case .plain, .quiet: AnyShapeStyle(.secondary)
        case .live: inks.live.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary)
        default: AnyShapeStyle(color(tone, inks: inks))
        }
    }

    static func status(_ token: String?, inks: FaceStyle.Inks = .system) -> Color? {
        switch token {
        case "good": inks.calm
        case "warn": inks.trouble
        case "bad": inks.bad
        default: nil
        }
    }

    static func series(_ count: Int, inks: FaceStyle.Inks = .system) -> [Color] {
        (0..<max(count, 1)).map { inks.series[$0 % inks.series.count] }
    }

    static func ramp(_ inks: FaceStyle.Inks = .system) -> Gradient {
        Gradient(colors: (0...4).map { shade(Double($0) / 4, inks: inks) })
    }

    static func shade(_ share: Double, inks: FaceStyle.Inks = .system) -> Color {
        inks.series[0].mix(with: inks.plate, by: 0.84 * (1 - min(max(share, 0), 1)), in: .perceptual)
    }
}
