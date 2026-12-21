import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `NativeAgentDesignTokens.swift` | Mac values: `NativeAgentShell` inks, fills and scrim, the card palette with its sheet ground one rung below, `QuietCard` for SwiftUI and AppKit, the `ShellRadius` ladder, `ShellSheetSize`, page metrics, the `hair` spacing step and brand; the rest of spacing lives in Shared |

enum NativeAgentShell {
    static let room       = Color.adaptive(dark: 0x12161F, light: 0xF7F6F3)
    static let rail       = Color.adaptive(dark: 0x121315, light: 0xF3F2EF)
    static let list       = Color.adaptive(dark: 0x17181B, light: 0xF5F4F1)
    static let text       = Color(nsColor: TranscriptLook.Mac.text)
    static let secondary  = Color(nsColor: TranscriptLook.Mac.secondary)
    static let tertiary   = Color(nsColor: NSColor(name: nil) {
        switch $0.name {
        case .vibrantDark: NSColor.white.withAlphaComponent(0.75)
        case .vibrantLight: NSColor.black.withAlphaComponent(0.7)
        case .darkAqua: NSColor.white.withAlphaComponent(0.4)
        case .aqua: NSColor.black.withAlphaComponent(0.45)
        default: .tertiaryLabelColor
        }
    })
    static let needsYou   = Color.adaptive(dark: 0x06B6D4, light: 0x0B5F76)
    static let trouble    = TranscriptLook.Mac.trouble
    static let calm       = Color.adaptive(dark: 0x34C759, light: 0x136224)

    static let quietFill  = Color(nsColor: .quaternarySystemFill)
    static let softFill   = primaryTint(dark: 0.08, light: 0.11)
    static let pressedFill = primaryTint(dark: 0.12, light: 0.16)
    static let hairline   = Color(nsColor: .separatorColor)
    static let scrim      = Color.black.opacity(0.55)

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
    static let sheetFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x28 / 255, green: 0x2A / 255, blue: 0x2D / 255, alpha: 1)
            : NSColor(srgbRed: 0.93, green: 0.925, blue: 0.918, alpha: 1)
    })
    static let cardStroke = Color(nsColor: QuietCard.nsCardStroke)
}

enum QuietCard {
    static var nsFill: NSColor { .quaternarySystemFill }
    static var nsCardStroke: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(white: 1, alpha: 0.12)
                : NSColor(white: 0, alpha: 0.06)
        }
    }

    static func nsRim(increasedContrast: Bool) -> NSColor {
        increasedContrast ? .separatorColor : nsCardStroke
    }

    static let fill = Color(nsColor: nsFill)

    static func rim(increasedContrast: Bool) -> Color {
        Color(nsColor: nsRim(increasedContrast: increasedContrast))
    }
}

enum ShellRadius {
    static let control = NativeAgentRadius.control
    static let inline = NativeAgentRadius.card
    static let card: CGFloat = 12
    static let plate: CGFloat = 18
    static let pane: CGFloat = 22
}

extension NativeAgentSpacing {
    static let hair: CGFloat = 2
}

enum ShellSheetSize {
    case page
    case form
    case reading
    case setup

    var minimum: CGSize {
        switch self {
        case .page: CGSize(width: 720, height: 520)
        case .form: CGSize(width: 480, height: 420)
        case .reading: CGSize(width: 560, height: 420)
        case .setup: CGSize(width: 600, height: 500)
        }
    }

    var ideal: CGSize {
        switch self {
        case .page: CGSize(width: 900, height: 700)
        case .setup: CGSize(width: 680, height: 640)
        case .form, .reading: minimum
        }
    }
}

enum TodayMetrics {
    static let contentWidth: CGFloat = 920
    static let topPadding = NativeAgentSpacing.pageTop
}

enum NativeAgentLayout {
    static let cardPadding: CGFloat = NativeAgentSpacing.lg
}

enum NativeAgentBrand {
    static let accentDeep   = Color(hex: 0x0E7490)
}
