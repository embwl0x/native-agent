import SwiftUI
// Blueprint: | `FaceTone.swift` | `FaceTone`: the shared drawing's one palette: a row tone's ink (quiet ones secondary, attention amber, failed red, done green, live the system accent), the status colour a drawing token wears (`good`, `warn` and `bad` only, so `accent` and every other token draws in the primary ink), twelve categorical series hues (blue, gold, rose, violet, slate and clay, then each deeper, a dark and a light variant apiece, none on a status hue or the teal, one for each of a sector's twelve parts) and the sequential ramp a cell grid shades by (the first series hue from quiet to full) |

enum FaceTone {
    static func color(_ tone: PartFace.Tone?) -> Color {
        switch tone ?? .plain {
        case .plain, .quiet: .secondary
        case .attention: .orange
        case .failed: .red
        case .done: .green
        case .live: .accentColor
        }
    }

    static func status(_ token: String?) -> Color? {
        switch token {
        case "good": color(.done)
        case "warn": color(.attention)
        case "bad": color(.failed)
        default: nil
        }
    }

    static let hues: [Color] = [
        .adaptive(dark: 0x7FB0FF, light: 0x4571C6),
        .adaptive(dark: 0xC3B351, light: 0x857500),
        .adaptive(dark: 0xF387C7, light: 0xAF4A88),
        .adaptive(dark: 0xC099FF, light: 0x835CBE),
        .adaptive(dark: 0xA7B2C5, light: 0x6B7587),
        .adaptive(dark: 0xD9A390, light: 0x986655),
        .adaptive(dark: 0x507ED3, light: 0x194292),
        .adaptive(dark: 0x918112, light: 0x574700),
        .adaptive(dark: 0xBC5694, light: 0x7B165A),
        .adaptive(dark: 0x8F68CB, light: 0x562C8B),
        .adaptive(dark: 0x778193, light: 0x3F4858),
        .adaptive(dark: 0xA57260, light: 0x673A2A)
    ]

    static func series(_ count: Int) -> [Color] {
        (0..<max(count, 1)).map { hues[$0 % hues.count] }
    }

    static var ramp: Gradient { Gradient(colors: [hues[0].opacity(0.14), hues[0]]) }
}
