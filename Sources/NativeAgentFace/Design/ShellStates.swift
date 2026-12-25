import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellStates.swift` | The Mac's two waiting faces: `NativeEmptyState` (a title, a line, at most one `ShellStateAction` and one way back, which may carry the own-control name the agent rings it by, at an inset its column chooses) and `ShellLoadingState` (a small spinner, still while its page is hidden, and what is being read), both in the word inks the HUD turns to its own |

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
    var way: ShellStateAction? = nil
    var inset: CGFloat = NativeAgentSpacing.xl

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                Text(title)
                    .font(ShellType.bodySemibold)
                    .foregroundStyle(ShellInk.text)
                if !detail.isEmpty {
                    Text(detail)
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if action != nil || way != nil {
                HStack(spacing: NativeAgentSpacing.sm) {
                    if let action { button(action).buttonStyle(.nativeAgentMain) }
                    if let way { button(way).buttonStyle(.shellPlain) }
                }
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func button(_ action: ShellStateAction) -> some View {
        Button(action.title, action: action.perform).ownControl(action.own).disabled(action.disabled)
    }
}

struct ShellLoadingState: View {
    var text: String?
    @Environment(\.facePageStage) private var pageStage
    @Environment(\.chatStage) private var chatStage
    private var pageShown: Bool { pageStage.shown && chatStage.shown }

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            ProgressView(value: pageShown ? nil : 0.0).progressViewStyle(.circular).controlSize(.small)
            if let text {
                Text(text)
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.quiet)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: NativeAgentShellLayout.controlHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
