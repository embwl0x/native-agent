import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `NativeAgentDesignTokens.swift` | Mac values: `NativeAgentShell` inks and fills, the card palette, `ShellRadius`, `ShellSheetSize`, page metrics, the older `NativeAgentTheme` statuses and brand; spacing lives in Shared |

enum NativeAgentShell {
    static let room       = Color.adaptive(dark: 0x12161F, light: 0xF7F6F3)
    static let rail       = Color.adaptive(dark: 0x121315, light: 0xF3F2EF)
    static let list       = Color.adaptive(dark: 0x17181B, light: 0xF5F4F1)
    static let text       = Color(nsColor: .labelColor)
    static let secondary  = Color(nsColor: NSColor(name: nil) {
        switch $0.name {
        case .vibrantDark: NSColor.white.withAlphaComponent(0.9)
        case .vibrantLight: NSColor.black.withAlphaComponent(0.85)
        case .aqua: NSColor.black.withAlphaComponent(0.6)
        default: .secondaryLabelColor
        }
    })
    static let tertiary   = Color(nsColor: NSColor(name: nil) {
        switch $0.name {
        case .vibrantDark: NSColor.white.withAlphaComponent(0.75)
        case .vibrantLight: NSColor.black.withAlphaComponent(0.7)
        case .darkAqua: NSColor.white.withAlphaComponent(0.4)
        case .aqua: NSColor.black.withAlphaComponent(0.45)
        default: .tertiaryLabelColor
        }
    })
    static let hoverInk   = text.opacity(0.75)
    static let needsYou   = Color.adaptive(dark: 0x06B6D4, light: 0x0B5F76)
    static let trouble    = TranscriptLook.Mac.trouble
    static let calm       = Color.adaptive(dark: 0x34C759, light: 0x136224)

    static let quietFill  = Color(nsColor: .quaternarySystemFill)
    static let softFill   = primaryTint(dark: 0.08, light: 0.11)
    static let pressedFill = primaryTint(dark: 0.12, light: 0.12)
    static let hairline   = Color(nsColor: .separatorColor)

    private static func primaryTint(dark: Double, light: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? NSColor.white.withAlphaComponent(dark) : NSColor.black.withAlphaComponent(light)
        })
    }
}

enum TodayPalette {
    static let cardFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x35 / 255, green: 0x37 / 255, blue: 0x3A / 255, alpha: 1)
            : NSColor(srgbRed: 0.985, green: 0.98, blue: 0.975, alpha: 1)
    })
    static let cardStroke = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.12)
            : NSColor(white: 0, alpha: 0.06)
    })
}

enum ShellRadius {
    static let control = NativeAgentRadius.control
    static let inline = NativeAgentRadius.card
    static let card: CGFloat = 12
    static let plate: CGFloat = 18
    static let pane: CGFloat = 22
}

enum ShellSheetSize {
    case page
    case form
    case reading

    var minimum: CGSize {
        switch self {
        case .page: CGSize(width: 720, height: 520)
        case .form: CGSize(width: 480, height: 420)
        case .reading: CGSize(width: 560, height: 420)
        }
    }

    var ideal: CGSize {
        switch self {
        case .page: CGSize(width: 900, height: 700)
        case .form, .reading: minimum
        }
    }
}

enum TodayMetrics {
    static let contentWidth: CGFloat = 920
    static let cardRadius = ShellRadius.card
    static let topPadding = NativeAgentSpacing.pageTop
}

enum NativeAgentLayout {
    static let cardPadding: CGFloat = NativeAgentSpacing.lg
}

enum NativeAgentTheme {
    static let ok = Color.green
    static let warn = Color.orange
    static let fail = Color.red
    static let info = Color.blue
}

enum NativeAgentBrand {
    static let accent       = Color(hex: 0x06B6D4)
    static let accentDeep   = Color(hex: 0x0E7490)
}
