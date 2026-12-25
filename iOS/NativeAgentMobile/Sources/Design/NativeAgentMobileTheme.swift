import CoreGraphics
import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `NativeAgentMobileTheme.swift` | `AlivePalette`, the phone's names for the shared inks, answer fill and washes (`NativeAgentMaterial`) with the surfaces only the phone has (plate fill, highlight, rim, solid surface, its quiet fill and hairline), plate glass, spacing, radius and layout, and the card presentation; compiled into the Share extension too, whose four `Colors` names read the palette |

enum AlivePalette {
    static let room = NativeAgentMaterial.room
    static let text = NativeAgentMaterial.text
    static let secondary = NativeAgentMaterial.secondary
    static let tertiary = NativeAgentMaterial.tertiary
    static let needsYou = NativeAgentMaterial.needsYou
    static let needsYouFill = NativeAgentMaterial.answer
    static let onNeedsYou = NativeAgentMaterial.onAnswer
    static let trouble = NativeAgentMaterial.trouble
    static let calm = NativeAgentMaterial.calm

    static let quietFill = NativeAgentMaterial.wash(dark: 0.05, light: 0.075)
    static let softFill = NativeAgentMaterial.softFill
    static let pressedFill = NativeAgentMaterial.pressedFill
    static let hairline = NativeAgentMaterial.wash(dark: 0.10, light: 0.14)

    static let fill = ink { $0 == .dark
        ? UIColor.white.withAlphaComponent(0.06)
        : UIColor(red: 1, green: 0.985, blue: 0.955, alpha: 0.36) }
    static let highlight = ink { $0 == .dark ? UIColor.white.withAlphaComponent(0.14) : UIColor.white.withAlphaComponent(0.85) }
    static let rim = ink { $0 == .dark
        ? UIColor.white.withAlphaComponent(0.05)
        : UIColor(red: 0.36, green: 0.26, blue: 0.16, alpha: 0.12) }
    static let solidSurface = Color.adaptive(dark: 0x292725, light: 0xFFFFFF)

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
