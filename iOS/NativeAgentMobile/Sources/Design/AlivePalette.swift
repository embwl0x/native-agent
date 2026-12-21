import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `AlivePalette.swift` | The haze's own light (the room glow, the presence dot and the thinking shimmer, never a control's tint) and the phone page metrics, the tab header's insets and every list row's insets among them; the palette itself is `AlivePalette` in `NativeAgentMobileTheme.swift` |


extension HazeColor {
    func control(dark: Bool, labelled: Bool) -> Color {
        guard !dark else { return Color(hex: labelled ? shades[1] : shades[0]) }
        let deep = UIColor(Color(hex: shades[1]))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        deep.getRed(&r, green: &g, blue: &b, alpha: &a)
        return Color(uiColor: UIColor(red: r * 0.7, green: g * 0.7, blue: b * 0.7, alpha: 1))
    }
}


enum AliveMetrics {
    static let cardRadius: CGFloat = 22
    static let faceCardRadius: CGFloat = 12
    static let dot: CGFloat = 12
    static let rowInsetH: CGFloat = 18
    static let rowInsetV: CGFloat = 14
    static let pageInset: CGFloat = 16
    static let headerInset: CGFloat = pageInset + NativeAgentSpacing.xs
    static let rootTop: CGFloat = 8
    static let headerBottom: CGFloat = 6
    static let titleRow: CGFloat = 44
    static let lineRow: CGFloat = 22
    static let stepMark: CGFloat = 28
    static let rowInsets = EdgeInsets(top: NativeAgentSpacing.sm, leading: NativeAgentSpacing.lg,
                                      bottom: NativeAgentSpacing.sm, trailing: NativeAgentSpacing.lg)
}
