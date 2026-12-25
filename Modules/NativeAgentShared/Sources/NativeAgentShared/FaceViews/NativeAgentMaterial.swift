import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `NativeAgentMaterial.swift` | `NativeAgentMaterial`: the one table of what the app is made of, named by meaning and read by the Mac window, the shared kit, the phone and their extensions: the room, the three inks (text, secondary, tertiary), what waits on the user (`needsYou`) and the button that answers it (`answer`, `onAnswer`), trouble, failure and calm, the washes a control wears and the type steps of a row (its corners are `NativeAgentRadius`, its main button `NativeAgentMainButton`); a device differs only where it is the reason (its own label colour, its text size); the glass of the HUD keeps its own inks (`FaceStyle.Inks.glass`) |

public enum NativeAgentMaterial {
    public static let room = Color.adaptive(dark: 0x12161F, light: 0xF7F6F3)

    #if canImport(AppKit)
    public static let text = Color(nsColor: TranscriptLook.Mac.text)
    public static let secondary = Color(nsColor: TranscriptLook.Mac.secondary)
    public static let tertiary = Color(nsColor: NSColor(name: nil) {
        switch $0.name {
        case .vibrantDark: NSColor.white.withAlphaComponent(0.75)
        case .vibrantLight: NSColor.black.withAlphaComponent(0.7)
        case .darkAqua: NSColor.white.withAlphaComponent(0.4)
        case .aqua: NSColor.black.withAlphaComponent(0.45)
        default: .tertiaryLabelColor
        }
    })
    #else
    public static let text = Color(uiColor: .label)
    public static let secondary = wash(dark: 0.55, light: 0.6)
    public static let tertiary = wash(dark: 0.4, light: 0.45)
    #endif

    public static let needsYou = Color.adaptive(dark: 0x06B6D4, light: 0x0B5F76)
    public static let answer = Color(hex: 0x0E7490)
    public static let onAnswer = Color.white
    public static let trouble = Color.adaptive(dark: 0xFF9F0A, light: 0x864800)
    public static let failure = Color.adaptive(dark: 0xFF7E77, light: 0xB32322)
    public static let calm = Color.adaptive(dark: 0x34C759, light: 0x136224)

    public static let softFill = wash(dark: 0.08, light: 0.11)
    public static let pressedFill = wash(dark: 0.12, light: 0.16)

    public static let rowTitle = Font.body.weight(.medium)
    #if os(iOS)
    public static let rowDetail = Font.subheadline
    #else
    public static let rowDetail = Font.callout
    #endif
    public static let rowValue = rowDetail.monospacedDigit()

    public static func wash(dark: Double, light: Double) -> Color {
        #if canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? NSColor.white.withAlphaComponent(dark) : NSColor.black.withAlphaComponent(light)
        })
        #else
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(dark) : UIColor.black.withAlphaComponent(light)
        })
        #endif
    }
}
