import CoreGraphics
import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `NativeAgentMobileTheme.swift` | The phone's one palette `AlivePalette` (the Mac's `NativeAgentShell` ink names where the meaning is the same: room, text, secondary, tertiary, needsYou, trouble, calm, fills and hairline; the one accent's fill and the ink drawn on it, white at 4.5:1 or better in both modes; then the phone's plate fill, highlight, rim and solid surface), plate glass, spacing, radius and layout, and the card presentation; compiled into the Share extension too, whose four `Colors` names read the palette |

enum AlivePalette {
    static let room = Color.adaptive(dark: 0x12161F, light: 0xF2EDE4)
    static let text = Color(uiColor: .label)
    static let secondary = ink { $0 == .dark
        ? UIColor.white.withAlphaComponent(0.72)
        : UIColor(red: 0x3C / 255, green: 0x3C / 255, blue: 0x43 / 255, alpha: 0.85) }
    static let tertiary = ink { $0 == .dark
        ? UIColor.white.withAlphaComponent(0.5)
        : UIColor(red: 0x3C / 255, green: 0x3C / 255, blue: 0x43 / 255, alpha: 0.62) }
    static let needsYou = Color.adaptive(dark: 0x65CCD2, light: 0x006B73)
    static let needsYouFill = ink { $0 == .dark
        ? UIColor(red: 0x00 / 255, green: 0x7A / 255, blue: 0x82 / 255, alpha: 1)
        : UIColor(red: 0x00 / 255, green: 0x6B / 255, blue: 0x73 / 255, alpha: 1) }
    static let onNeedsYou = Color.white
    static let trouble = Color.adaptive(dark: 0xFF9F0A, light: 0x864800)
    static let calm = Color.adaptive(dark: 0x34C759, light: 0x136224)

    static let quietFill = wash(dark: 0.05, light: 0.075)
    static let softFill = wash(dark: 0.08, light: 0.11)
    static let pressedFill = wash(dark: 0.12, light: 0.16)
    static let hairline = wash(dark: 0.10, light: 0.14)

    static let fill = ink { $0 == .dark
        ? UIColor.white.withAlphaComponent(0.06)
        : UIColor(red: 1, green: 0.985, blue: 0.955, alpha: 0.36) }
    static let highlight = ink { $0 == .dark ? UIColor.white.withAlphaComponent(0.14) : UIColor.white.withAlphaComponent(0.85) }
    static let rim = ink { $0 == .dark
        ? UIColor.white.withAlphaComponent(0.05)
        : UIColor(red: 0.36, green: 0.26, blue: 0.16, alpha: 0.12) }
    static let solidSurface = Color.adaptive(dark: 0x292725, light: 0xFFFFFF)

    private static func wash(dark: Double, light: Double) -> Color {
        ink { $0 == .dark ? UIColor.white.withAlphaComponent(dark) : UIColor.black.withAlphaComponent(light) }
    }

    private static func ink(_ resolve: @escaping @Sendable (UIUserInterfaceStyle) -> UIColor) -> Color {
        Color(uiColor: UIColor { resolve($0.userInterfaceStyle) })
    }
}

enum NativeAgentMobileTheme {
    private static let plateTint = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.28)
            : UIColor.white.withAlphaComponent(0.58)
    })

    static var plateGlass: Glass { .clear.tint(plateTint) }

    enum Colors {
        static let canvas = AlivePalette.room
        static let secondary = AlivePalette.secondary
        static let trouble = AlivePalette.trouble
        static let accent = AlivePalette.needsYou
    }

    typealias Spacing = NativeAgentSpacing
    typealias Radius = NativeAgentRadius

    enum Layout {
        static let controlHeight: CGFloat = 44
        static let hairline: CGFloat = 1
    }
}

extension NativeAgentRadius {
    static let composer: CGFloat = 16
    static let plate: CGFloat = 18
}

extension View {
    func mobileCard() -> some View {
        padding(NativeAgentMobileTheme.Spacing.lg)
            .background(AlivePalette.solidSurface,
                        in: RoundedRectangle(cornerRadius: NativeAgentMobileTheme.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: NativeAgentMobileTheme.Radius.card)
                    .strokeBorder(AlivePalette.hairline, lineWidth: NativeAgentMobileTheme.Layout.hairline)
            }
    }
}
