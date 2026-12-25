import NativeAgentShared
import SwiftUI
// Blueprint: | `ComposerSend.swift` | `ComposerSend`: Send, always Send, and Stop beside it in a place of its own while a turn runs, the same pair in every composer; `ComposerFoot`: the one line of constant height under a composer that says why its words can't go, what an act on it came to, and where else a turn runs |

struct ComposerSend: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let stop: (() -> Void)?
    let readiness: () -> ComposerReadiness
    let onSend: () -> Void

    var body: some View {
        let readiness = readiness()
        let ready = readiness == .ready
        let running = stop != nil
        HStack(spacing: NativeAgentSpacing.xs) {
            ZStack {
                if let stop {
                    Button(action: stop) { disc("stop.fill", ShellType.label, lit: true) }
                        .buttonStyle(.shellGlyph)
                        .shellKeyboardTarget(.stop)
                        .help("Stop this turn")
                        .accessibilityLabel("Stop")
                        .ownControl(.stop)
                        .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion))
                }
            }
            .frame(width: NativeAgentShellLayout.sendButtonSize, height: NativeAgentShellLayout.sendButtonSize)
            .animation(Animation.respecting(NativeAgentMotion.popCurve, reduceMotion: reduceMotion), value: running)

            Button(action: onSend) { disc("arrow.forward", ShellType.body, lit: ready) }
                .buttonStyle(.shellGlyph)
                .shellKeyboardTarget(.send)
                .disabled(!ready)
                .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: ready)
                .help(readiness.reason ?? (running ? "Send. I take it at my next step." : "Send"))
                .accessibilityLabel("Send")
                .accessibilityHint(readiness.reason ?? (running ? "I take it at my next step" : ""))
                .ownControl(.send)
        }
    }

    private func disc(_ glyph: String, _ font: Font, lit: Bool) -> some View {
        Image(systemName: glyph)
            .font(font)
            .frame(width: NativeAgentShellLayout.sendButtonSize, height: NativeAgentShellLayout.sendButtonSize)
            .background(lit ? NativeAgentShell.pressedFill : NativeAgentShell.quietFill, in: Circle())
            .foregroundStyle(lit ? ShellInk.text : ShellInk.faint)
            .contentShape(Circle())
    }
}

struct ComposerFoot<Resting: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let draft: ChatComposerDraft
    let readiness: () -> ComposerReadiness
    @ViewBuilder var resting: Resting

    var body: some View {
        let reason = readiness().reason
        let note = draft.notes.current ?? draft.remark
        HStack(spacing: NativeAgentSpacing.md) {
            ZStack(alignment: .leading) {
                if let note {
                    line(note).transition(NativeAgentMotion.pop(reduceMotion: reduceMotion, anchor: .leading))
                } else {
                    resting.transition(NativeAgentMotion.fade)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(NativeAgentMotion.crossfade, value: note)
            if let reason {
                line(reason)
                    .foregroundStyle(ShellInk.text)
                    .layoutPriority(1)
                    .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion, anchor: .trailing))
            }
        }
        .foregroundStyle(ShellInk.quiet)
        .animation(Animation.respecting(NativeAgentMotion.popCurve, reduceMotion: reduceMotion), value: reason)
        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
        .frame(height: NativeAgentSpacing.xl)
        .onChange(of: note) { _, note in announce(note) }
        .onChange(of: reason) { _, reason in announce(reason) }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(ShellType.caption).lineLimit(1).truncationMode(.tail).help(text)
    }

    private func announce(_ words: String?) {
        if let words { AccessibilityNotification.Announcement(words).post() }
    }
}

extension ComposerFoot where Resting == EmptyView {
    init(draft: ChatComposerDraft, readiness: @escaping () -> ComposerReadiness) {
        self.init(draft: draft, readiness: readiness) { EmptyView() }
    }
}
