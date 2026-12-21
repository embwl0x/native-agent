import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SystemToastBar.swift` | Phone toast presentation and dismissal, and the Mac connection chip with its detail popover |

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
        .animation(Animation.respecting(AppMotion.snappy, reduceMotion: reduceMotion), value: center.queue.map(\.id))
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



struct MacStatusChip: View {
    var speaksAsAgent = false
    @Environment(PairedMacClient.self) private var bridgeClient
    private let sync = iCloudSyncEngine.shared
    @State private var showDetail = false

    private var connection: NAPhoneConnection { bridgeClient.connection }

    var body: some View {
        Button {
            showDetail = true
        } label: {
            Group {
                if speaksAsAgent {
                    Text(AliveConnection.line(connection))
                        .font(.subheadline)
                        .foregroundStyle(AlivePalette.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else {
                    Label(AliveConnection.line(connection), systemImage: connection.holds ? "checkmark.icloud" : "icloud.slash")
                        .font(.caption)
                        .foregroundStyle(AlivePalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mac connection: \(AliveConnection.line(connection))")
        .popover(isPresented: $showDetail) {
            MacStatusDetail(connection: connection,
                            lastSeenAt: bridgeClient.lastSeenAt, lastSnapshotReadAt: sync.lastSyncAt)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct MacStatusDetail: View {
    let connection: NAPhoneConnection
    let lastSeenAt: Date?
    let lastSnapshotReadAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            HStack(spacing: NativeAgentSpacing.sm) {
                AliveFactDot(state: connection.headline.state, size: 10)
                Text(AliveConnection.line(connection))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(AlivePalette.text)
            }
            ForEach(connection.facts, id: \.label) { item in
                AliveConnectionFactLine(label: item.label, fact: item.fact)
            }
            if let lastSeenAt {
                LabeledContent("Mac last seen") {
                    Text(lastSeenAt, style: .relative).foregroundStyle(AlivePalette.secondary)
                }
                .font(.footnote)
            }
            if let lastSnapshotReadAt {
                LabeledContent("Last snapshot read") {
                    Text(lastSnapshotReadAt, style: .relative).foregroundStyle(AlivePalette.secondary)
                }
                .font(.footnote)
            }
        }
        .padding(NativeAgentSpacing.lg)
        .frame(minWidth: 240, maxWidth: 300, alignment: .leading)
        .foregroundStyle(AlivePalette.text, AlivePalette.secondary, AlivePalette.tertiary)
    }

}
