import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellStates.swift` | The Mac's two waiting faces: `NativeEmptyState` (a title, a line and at most one `ShellStateAction`, which may carry the own-control name the agent rings it by) and `ShellLoadingState` (a small spinner and what is being read) |

struct ShellStateAction {
    let title: String
    var own: OwnControlName? = nil
    var disabled = false
    let perform: @MainActor () -> Void
}

struct NativeEmptyState: View {
    var title: String
    var detail: String
    var action: ShellStateAction? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                Text(title)
                    .font(ShellType.bodySemibold)
                    .foregroundStyle(NativeAgentShell.text)
                if !detail.isEmpty {
                    Text(detail)
                        .font(ShellType.label)
                        .foregroundStyle(NativeAgentShell.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let action {
                Button(action.title, action: action.perform)
                    .buttonStyle(.shellProminent)
                    .ownControl(action.own)
                    .disabled(action.disabled)
            }
        }
        .padding(NativeAgentSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ShellLoadingState: View {
    var text: String?

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            ProgressView().controlSize(.small)
            if let text {
                Text(text)
                    .font(ShellType.label)
                    .foregroundStyle(NativeAgentShell.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: NativeAgentShellLayout.controlHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
