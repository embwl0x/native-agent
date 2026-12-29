import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
// Blueprint: | `Color+Hex.swift` | Fixed and appearance-aware SwiftUI hex colors |

public extension Color {
    static func adaptive(dark: UInt, light: UInt) -> Color {
        #if canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? dark : light))
        })
        #else
        Color(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? dark : light)) })
        #endif
    }

    init(hex: UInt, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }

    init?(hex: String) {
        var h = hex.trimmingCharacters(in: .alphanumerics.inverted)
        guard h.count == 6 || h.count == 8 else { return nil }
        if h.count == 6 { h = "FF" + h }
        var int: UInt64 = 0
        let scanner = Scanner(string: h)
        guard unsafe scanner.scanHexInt64(&int), scanner.isAtEnd else { return nil }
        let a = Double((int >> 24) & 0xFF) / 255
        let r = Double((int >> 16) & 0xFF) / 255
        let g = Double((int >> 8) & 0xFF) / 255
        let b = Double(int & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}
