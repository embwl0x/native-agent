import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `SystemToastBar.swift` | Platform notice rendering; values, queue and timers belong to NativeAgentShared |


struct NoticeLane: View {
    let centers: [SystemToastCenter]

    var body: some View {
        HouseGlassContainer(spacing: 0) {
            VStack(spacing: NativeAgentSpacing.sm) {
                ForEach(centers, id: \.id) { center in
                    NoticeLaneColumn(center: center)
                }
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, NativeAgentSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

private struct NoticeLaneColumn: View {
    private static let maxVisible = 3
    let center: SystemToastCenter
    @State private var notices: [SystemToast] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: NativeAgentSpacing.sm) {
            ForEach(notices) { notice in
                NoticePill(text: notice.text, kind: notice.kind) { center.dismiss(notice.id) }
                    .transition(NativeAgentMotion.fade)
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: notices.map(\.id))
        .task(id: center.id) {
            for await queue in center.updates() { notices = Array(queue.suffix(Self.maxVisible)) }
        }
    }
}

struct NoticePill: View {
    let text: String
    var kind: SystemToast.Kind? = nil
    var onDismiss: (() -> Void)? = nil

    private var tint: Color {
        switch kind {
        case .info, nil: NativeAgentShell.secondary
        case .warn, .error: NativeAgentShell.trouble
        case .success: NativeAgentShell.calm
        }
    }

    private var icon: String {
        switch kind {
        case .info, nil: "info.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .success: "checkmark.circle.fill"
        }
    }

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            HStack(spacing: NativeAgentSpacing.sm) {
                if kind != nil {
                    Image(systemName: icon)
                        .foregroundStyle(tint)
                }
                Text(text)
                    .font(ShellType.label)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(kind.map { "\($0.rawValue.capitalized): \(text)" } ?? text)
            if let onDismiss {
                ShellCloseGlyph(label: "Dismiss") { onDismiss() }
            }
        }
        .padding(.horizontal, NativeAgentSpacing.md)
        .padding(.vertical, NativeAgentSpacing.sm)
        .houseSurface(in: Capsule(style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
