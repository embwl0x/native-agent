import AppKit
import Combine
import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptStyle.swift` | Layout tokens, the transcript's text zoom and its one scale and font, and `transcriptFont`, the same font for composers and transcript-hosted views; `TranscriptInk`, its AppKit inks, its cards' fill and rim `QuietCard`'s |

enum TranscriptMetrics {
    static let column = NativeAgentShellLayout.roomColumn
    static let gutter = NativeAgentShellLayout.roomGutter
    static let bubblePadH: CGFloat = NativeAgentSpacing.lg
    static let bubblePadV: CGFloat = NativeAgentSpacing.md
    static let userCorners = NativeAgentShellLayout.userBubbleCorners
    static let codePadH: CGFloat = NativeAgentSpacing.sm
    static let codePadV: CGFloat = NativeAgentSpacing.sm
    static let codeRadius = NativeAgentRadius.inline
    static let documentInset: CGFloat = NativeAgentSpacing.sm
    static let topFade: CGFloat = 24
    static let bottomFade: CGFloat = NativeAgentShellLayout.composerClearanceMargin
}

enum TranscriptInk {
    static var userBubble: NSColor { NSColor(NativeAgentShell.softFill) }
    static var codeFill: NSColor { QuietCard.nsFill }
    static var trouble: NSColor { TranscriptLook.Mac.troubleInk }
    static var hairline: NSColor { NSColor(NativeAgentShell.hairline) }
    private static var increasedContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static var contrastRim: NSColor? { increasedContrast ? rim : nil }
    static var rim: NSColor { QuietCard.nsRim(increasedContrast: increasedContrast) }
}

@MainActor
enum TranscriptTextScale {
    nonisolated static let defaultsKey = "transcriptTextScale"
    struct Changed: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
    }
    nonisolated static let range: ClosedRange<Double> = 0.8...1.6
    static let step = 0.1

    static var value: CGFloat {
        zoom(UserDefaults.standard.double(forKey: defaultsKey))
    }

    static var scale: CGFloat {
        scale(UserDefaults.standard.double(forKey: defaultsKey), mac: BoardGeometry.macTextScale)
    }

    nonisolated static func zoom(_ stored: Double) -> CGFloat {
        CGFloat(stored == 0 ? 1 : min(max(stored, range.lowerBound), range.upperBound))
    }

    nonisolated static func scale(_ stored: Double, mac: CGFloat) -> CGFloat {
        zoom(stored) * mac
    }

    nonisolated static func font(_ size: CGFloat, weight: NSFont.Weight = .regular, scale: CGFloat) -> NSFont {
        TranscriptLook.Mac.font(size, scale: scale, weight: weight)
    }

    static func nudge(_ direction: Int) {
        set(Double(value) + step * Double(direction))
    }

    static func set(_ size: Double) {
        let next = min(max(size, range.lowerBound), range.upperBound)
        let rounded = (next * 10).rounded() / 10
        guard rounded != Double(value) else { return }
        UserDefaults.standard.set(rounded, forKey: defaultsKey)
        NotificationCenter.default.post(Changed())
    }
}

private struct TranscriptZoomFont: ViewModifier {
    let size: CGFloat
    let weight: NSFont.Weight
    @AppStorage(TranscriptTextScale.defaultsKey) private var stored = 0.0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var mac = BoardGeometry.macTextScale

    func body(content: Content) -> some View {
        content
            .font(Font(TranscriptTextScale.font(size, weight: weight, scale: TranscriptTextScale.scale(stored, mac: mac)) as CTFont))
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage.name)) { _ in
                mac = BoardGeometry.macTextScale
            }
            .onChange(of: dynamicTypeSize) { _, _ in mac = BoardGeometry.macTextScale }
    }
}

extension View {
    func transcriptFont(_ size: CGFloat = ShellType.bodySize, weight: NSFont.Weight = .regular) -> some View {
        modifier(TranscriptZoomFont(size: size, weight: weight))
    }
}
