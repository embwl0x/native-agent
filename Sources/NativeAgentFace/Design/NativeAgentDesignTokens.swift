import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `NativeAgentDesignTokens.swift` | Mac values: `NativeAgentShell`, the shell's names for the shared inks and washes (`NativeAgentMaterial`) with the grounds, fills, lift and scrim only the Mac has, the card palette with its sheet ground one rung below, `QuietCard` for SwiftUI and AppKit, a system fill as an ordinary window draws it where the HUD's vibrant appearance would paint it solid (`unblended`), the `ShellRadius` ladder, `ShellSheetSize`, page metrics and the `hair` spacing step; the rest of spacing lives in Shared |

enum NativeAgentShell {
    static let room       = NativeAgentMaterial.room
    static let rail       = Color.adaptive(dark: 0x121315, light: 0xF3F2EF)
    static let list       = Color.adaptive(dark: 0x17181B, light: 0xF5F4F1)
    static let text       = NativeAgentMaterial.text
    static let secondary  = NativeAgentMaterial.secondary
    static let tertiary   = NativeAgentMaterial.tertiary
    static let needsYou   = NativeAgentMaterial.needsYou
    static let trouble    = NativeAgentMaterial.trouble
    static let calm       = NativeAgentMaterial.calm

    static let lift       = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.12) : NSColor.white.withAlphaComponent(0.7)
    })
    static let quietFill  = Color(nsColor: .quaternarySystemFill)
    static let softFill   = NativeAgentMaterial.softFill
    static let pressedFill = NativeAgentMaterial.pressedFill
    static let hairline   = Color(nsColor: .separatorColor)
    static let scrim      = Color.black.opacity(0.55)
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

extension NSColor {
    var unblended: NSColor {
        NSColor(name: nil) { appearance in
            guard appearance.allowsVibrancy else { return self }
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            var plain = self
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                plain = self.usingColorSpace(.sRGB) ?? self
            }
            return plain
        }
    }
}

enum QuietCard {
    static let nsFill = NSColor.quaternarySystemFill.unblended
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
    static let inline = NativeAgentRadius.inline
    static let card = NativeAgentRadius.card
    static let plate = NativeAgentRadius.plate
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
