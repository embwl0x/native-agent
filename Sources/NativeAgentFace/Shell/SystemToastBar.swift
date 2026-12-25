import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `SystemToastBar.swift` | Platform notice rendering; values, queue and timers belong to NativeAgentShared |


struct BodyNoticeLane: View {
    @Environment(AppModel.self) private var appModel
    @State private var shown: Set<UUID> = []

    var body: some View {
        NoticeLane(centers: [appModel.systemToasts])
            .onChange(of: appModel.countPart("toastQueues") { face in
                face?.statuses.toastQueues.values.flatMap { $0 }
                    .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            }, initial: true) { _, toasts in
                guard let toasts else { return }
                for id in shown.subtracting(toasts.map(\.id)) { appModel.systemToasts.dismiss(id) }
                for toast in toasts where !shown.contains(toast.id) {
                    appModel.systemToasts.push(SystemToast(kind: toast.kind, text: toast.text, autoDismissAfter: nil, id: toast.id, createdAt: toast.createdAt))
                }
                shown = Set(toasts.map(\.id))
            }
    }
}

struct NoticeLane: View {
    let centers: [SystemToastCenter]
    var kinds: Set<SystemToast.Kind>? = nil

    var body: some View {
        HouseGlassContainer(spacing: 0) {
            VStack(spacing: NativeAgentSpacing.sm) {
                ForEach(centers, id: \.id) { center in
                    NoticeLaneColumn(center: center, kinds: kinds)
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
    let kinds: Set<SystemToast.Kind>?
    @State private var notices: [SystemToast] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: NativeAgentSpacing.sm) {
            ForEach(notices) { notice in
                NoticePill(text: notice.text, kind: notice.kind) { center.dismiss(notice.id) }
                    .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion, anchor: .top))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: notices.map(\.id))
        .task(id: center.id) {
            for await queue in center.updates() { notices = Array(queue.filter { kinds?.contains($0.kind) ?? true }.suffix(Self.maxVisible)) }
        }
    }
}

struct NoticePill: View {
    let text: String
    var kind: SystemToast.Kind? = nil
    var onDismiss: (() -> Void)? = nil

    private var tint: ShellInk? {
        switch kind {
        case .info, nil: nil
        case .warn, .error: .trouble
        case .success: .calm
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
                    if kind == .success, let tint {
                        Image(systemName: icon).foregroundStyle(tint)
                            .motionArrival(from: NativeAgentMotion.markScale, curve: NativeAgentMotion.popCurve.delay(NativeAgentMotion.quickDuration))
                    } else if let tint {
                        Image(systemName: icon).foregroundStyle(tint)
                    } else {
                        Image(systemName: icon).foregroundStyle(ShellInk.quiet)
                    }
                }
                Text(text)
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.text)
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
