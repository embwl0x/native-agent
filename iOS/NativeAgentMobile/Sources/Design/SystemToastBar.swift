import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SystemToastBar.swift` | Phone toast presentation and dismissal |

public struct iOSSystemToastBar: View {
    private static let maxVisible = 3

    let center: SystemToastCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(center: SystemToastCenter) {
        self.center = center
    }

    public var body: some View {
        let visibleToasts = Array(center.queue.suffix(Self.maxVisible))

        GlassEffectContainer(spacing: NativeAgentSpacing.sm) {
            pillStack(visibleToasts)
        }
    }

    private func pillStack(_ visibleToasts: [SystemToast]) -> some View {
        VStack(spacing: NativeAgentSpacing.sm) {
            ForEach(visibleToasts) { toast in
                iOSSystemToastPill(toast: toast) {
                    center.dismiss(toast.id)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, NativeAgentSpacing.lg)
        .padding(.top, NativeAgentSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .center)
        .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: center.queue.map(\.id))
        .allowsHitTesting(!center.queue.isEmpty)
    }
}

private struct iOSSystemToastPill: View {
    let toast: SystemToast
    let onDismiss: () -> Void

    private var icon: String {
        switch toast.kind {
        case .info: return "info.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    var body: some View {
        HStack(spacing: NativeAgentSpacing.md) {
            HStack(spacing: NativeAgentSpacing.md) {
                Image(systemName: icon)
                    .foregroundStyle(toast.kind == .error || toast.kind == .warn ? AlivePalette.trouble : AlivePalette.secondary)
                    .accessibilityHidden(true)
                Text(toast.text)
                    .font(.subheadline)
                    .foregroundStyle(AlivePalette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(toast.kind.rawValue.capitalized): \(toast.text)")

            Spacer(minLength: NativeAgentSpacing.sm)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AlivePalette.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, NativeAgentSpacing.lg)
        .padding(.vertical, NativeAgentSpacing.sm)
        .frame(maxWidth: 520)
        .aliveGlass(in: RoundedRectangle(cornerRadius: NativeAgentMobileTheme.Radius.composer, style: .continuous),
                    interactive: true, tint: AlivePalette.room.opacity(0.5))
        .accessibilityElement(children: .contain)
    }
}
