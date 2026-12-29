import AppKit
import NativeAgentShared
import SwiftUI
import UniformTypeIdentifiers
// Blueprint: | `ComposerField.swift` | `ComposerField`: the one text field every chat composer writes in, one draft per place, with its keys and the slash list growing up from it; `SlashSuggestions`: what the leading word matches, computed once, its marked row kept while it still matches |

struct SlashSuggestions: Equatable {
    let word: String
    let commands: [ChatSlashCommandDescriptor]
    var marked: ChatSlashCommandDescriptor.ID

    init?(_ text: String, keeping marked: ChatSlashCommandDescriptor.ID?) {
        guard text.first == "/", !text.contains(where: \.isWhitespace) else { return nil }
        word = String(text.dropFirst())
        let asked = word.lowercased()
        commands = ChatSlashCommandRegistry.all.filter { asked.isEmpty || $0.command.hasPrefix(asked) }
        guard let first = commands.first else { return nil }
        self.marked = commands.first { $0.id == marked }?.id ?? first.id
    }

    var command: ChatSlashCommandDescriptor? { commands.first { $0.id == marked } }

    mutating func step(_ by: Int) {
        guard let index = commands.firstIndex(where: { $0.id == marked }) else { return }
        marked = commands[min(max(index + by, 0), commands.count - 1)].id
    }
}

struct ComposerField: View {
    @Environment(\.hudInk) private var hud
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.composerTakes) private var takes
    let draft: ChatComposerDraft
    let placeholder: String
    var active = true
    var lines: ClosedRange<Int> = 1...5
    @FocusState.Binding var focused: Bool
    var tabInto: ((Bool) -> Bool)?
    var suggestsCommands = false
    let onSend: () -> Void
    @State private var suggestions: SlashSuggestions?

    var body: some View {
        TextField(placeholder, text: draft.textBinding,
                  prompt: hud ? Text(placeholder).foregroundStyle(Color.white.opacity(HUDGlass.secondaryInk)) : nil,
                  axis: .vertical)
            .textFieldStyle(.plain)
            .accessibilityLabel(placeholder)
            .accessibilityIdentifier(FaceComposerFocus.identifier(session: draft.sessionId, active: active && !quietOffscreenRead))
            .accessibilityHint(suggestions?.command?.helpLine ?? "")
            .transcriptFont()
            .foregroundStyle(ShellInk.text)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .focused($focused)
            .shellComposerKeyboardTarget(
                draft, isFocused: active && focused, focus: { focused = true }, tabInto: tabInto,
                suggestionKey: suggestionKey, onPaste: takes?.callAsFunction
            )
            .onSubmit(onSend)
            .onPasteCommand(of: [.fileURL, .image]) { takes?($0) }
            .onChange(of: draft.text) { _, text in
                guard suggestsCommands else { return }
                let next = SlashSuggestions(text, keeping: suggestions?.marked)
                if suggestions != next { suggestions = next }
            }
            .onChange(of: [draft.sessionId: draft.takeUps]) { before, now in if active, before.keys == now.keys { focused = true } }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .bottomLeading) {
                    if let suggestions {
                        SlashCommandMenu(suggestions: suggestions, onSelect: choose)
                            .fixedSize()
                            .houseSurface(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
                            .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottomLeading))
                    }
                }
                .alignmentGuide(.top) { $0[.bottom] + NativeAgentShellLayout.menuRowHeight }
                .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: suggestions == nil)
            }
    }

    private func choose(_ command: ChatSlashCommandDescriptor) {
        suggestions = nil
        draft.edit("/" + command.selection)
        if command.placeholder.isEmpty { onSend() }
        focused = true
    }

    private func suggestionKey(_ keyCode: UInt16) -> Bool {
        guard var next = suggestions else { return false }
        switch keyCode {
        case 126, 125:
            next.step(keyCode == 126 ? -1 : 1)
            suggestions = next
            if let command = next.command { AccessibilityNotification.Announcement(command.helpLine).post() }
        case 36, 76:
            guard let command = next.command else { return false }
            choose(command)
        case 53: suggestions = nil
        default: return false
        }
        return true
    }
}
