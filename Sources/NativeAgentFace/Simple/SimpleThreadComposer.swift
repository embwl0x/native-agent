import AppKit
import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `SimpleThreadComposer.swift` | Thread-bound drafts clear at send and come back if the send is refused; shared send and accessibility |

struct SimpleComposer: View {
    let thread: String
    let placeholder: String
    var recipient: String?
    var note: String?
    var alternate: (title: String, send: (String) async -> Bool)?
    let send: (String) async -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @Environment(AppModel.self) private var appModel
    private var draftSubject: String { "simple-thread/\(thread)" }
    private var text: Binding<String> { appModel.editBinding(draftSubject, seed: "") }
    @State private var sending = false
    @State private var request: Task<Void, Never>?

    private var trimmed: String { text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sendable: Bool { !sending && !trimmed.isEmpty }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: NativeAgentShellLayout.composerRadius, style: .continuous)
    }

    var body: some View {
        HouseGlassContainer {
            VStack(alignment: .leading, spacing: NativeAgentShellLayout.plateGap) {
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                    if let recipient { ComposerRecipientChip(name: recipient) }
                    TextField(recipient == nil ? placeholder : "Message…", text: text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .transcriptFont()
                        .lineLimit(1...8)
                        .focused($focused)
                        .onSubmit { submit() }
                        .accessibilityLabel(placeholder)
                }
                HStack(alignment: .center, spacing: NativeAgentSpacing.xs) {
                    Text(note ?? "")
                        .font(ShellType.caption)
                        .foregroundStyle(NativeAgentShell.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if sending {
                        Button("Cancel waiting") { request?.cancel() }
                            .buttonStyle(.shellPlain)
                            .font(ShellType.labelMedium)
                    }
                    if let alternate {
                        Button(alternate.title) { submit(alternate.send) }
                            .buttonStyle(.shellPlain)
                            .font(ShellType.labelMedium)
                            .disabled(!sendable)
                    }
                    Button(action: { submit() }) {
                        Image(systemName: "arrow.right")
                            .font(ShellType.body)
                            .frame(width: 36, height: 36)
                            .background(
                                sendable ? NativeAgentShell.pressedFill : NativeAgentShell.quietFill,
                                in: Circle()
                            )
                            .foregroundStyle(sendable ? NativeAgentShell.text : NativeAgentShell.tertiary)
                    }
                    .buttonStyle(.shellGlyph)
                    .disabled(!sendable)
                    .help("Send")
                    .accessibilityLabel("Send")
                    .ownControl(.send)
                }
            }
            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
            .padding(.top, NativeAgentSpacing.md)
            .padding(.bottom, NativeAgentSpacing.md)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { focused = true }
                HazeBottomGlow(cornerRadius: NativeAgentShellLayout.composerRadius)
            }
            .houseSurface(in: shape, opaqueFill: Color(nsColor: .controlBackgroundColor))
            .overlay {
                shape
                    .strokeBorder(NativeAgentShell.text, lineWidth: focused ? 2 : 0)
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: focused)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .simpleRoomColumn(gutter: 0)
        .padding(.bottom, NativeAgentSpacing.xl)
    }

    private func submit(_ route: ((String) async -> Bool)? = nil) {
        guard sendable else { return }
        let draft = text.wrappedValue
        let origin = draftSubject
        let message = trimmed
        let deliver = route ?? send
        appModel.acceptEditDraft(origin, submitted: draft, saved: "")
        sending = true
        request = Task { @MainActor in
            defer { sending = false; request = nil }
            guard !(await deliver(message)) else { return }
            let typed = appModel.editDraft(origin, seed: "")
            appModel.setEditDraft(typed.isEmpty ? draft : draft + "\n" + typed, for: origin)
        }
    }
}
