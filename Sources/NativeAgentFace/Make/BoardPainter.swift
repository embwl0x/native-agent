import AppKit
import CoreGraphics
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `BoardPainter.swift` | `BoardPalette`: the Mac board's native appearance colours |

enum BoardPalette {
    static let names = BoardDocument.PaintColor.allCases.map(\.rawValue)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
                           alpha: 1)
        })
    }

    static func fill(_ name: String?) -> Color {
        guard let color = BoardDocument.PaintColor(name: name) else { return TodayPalette.cardFill }
        let dark: UInt32 = switch color {
        case .green: 0x2F4033
        case .yellow: 0x4A4228
        case .purple: 0x3D3550
        case .blue: 0x2D3A4C
        case .peach: 0x4C382E
        case .ink: 0xE6E3DE
        case .white: 0
        }
        return color == .white ? TodayPalette.cardFill : dynamic(light: color.paperFill, dark: dark)
    }

    static func words(_ name: String?, table: Bool = false) -> Color {
        typealias Paint = BoardDocument.PaintColor
        return Paint(name: name) == .ink ? dynamic(light: Paint.paperOnInk, dark: Paint.paperInk)
            : table ? dynamic(light: Paint.paperInk, dark: Paint.paperOnInk) : NativeAgentShell.text
    }

    static func line(_ name: String?) -> Color {
        guard let color = BoardDocument.PaintColor(name: name ?? BoardDocument.PaintColor.ink.rawValue) else { return NativeAgentShell.secondary }
        let dark: UInt32 = switch color {
        case .green: 0x7CC48A
        case .yellow: 0xE0C25A
        case .purple: 0xB49BE6
        case .blue: 0x8DB2E8
        case .peach: 0xEDA27E
        case .white: 0xD0D0D0
        case .ink: 0
        }
        return color == .ink ? NativeAgentShell.text : dynamic(light: color.paperLine, dark: dark)
    }
    static func paint(textScale: CGFloat) -> BoardPainter.Palette {
        .init(fill: fill, words: words, line: line, cardFill: TodayPalette.cardFill, cardStroke: TodayPalette.cardStroke,
              caption: .system(size: ShellType.captionSize * textScale))
    }
}
