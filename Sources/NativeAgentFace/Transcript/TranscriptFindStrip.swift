import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptFindStrip.swift` | `TranscriptFindStrip`, `transcriptFind`: the find line any chat lays over its own top, in the house's glass: the words, the count, older, newer and close, by key, by pointer and to VoiceOver; the document has its height as room at the top while it stands (`makeFindRoom`), and nothing being read moves |

struct TranscriptFindStrip: View {
    static let height = NativeAgentShellLayout.controlHeight + 2 * NativeAgentSpacing.xs
    static let room = height + 2 * NativeAgentSpacing.sm

    let find: TranscriptFind
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            TextField("Find in this conversation", text: Binding(get: { find.words }, set: { find.look(for: $0) }))
                .textFieldStyle(.plain)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.text)
                .focused($focused)
                .onSubmit { find.step(NSEvent.modifierFlags.contains(.shift) ? .newer : .older) }
                .accessibilityIdentifier("transcript.find.field")
            if let line = find.line {
                Text(line)
                    .font(ShellType.caption)
                    .monospacedDigit()
                    .foregroundStyle(find.issue == nil ? ShellInk.quiet : ShellInk.trouble)
                    .lineLimit(1)
                    .help(line)
                    .layoutPriority(find.issue == nil ? 1 : 0)
                    .accessibilityIdentifier("transcript.find.count")
            } else if find.isLooking {
                Text("Looking…")
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
                    .lineLimit(1)
                    .transition(.asymmetric(insertion: .opacity.animation(NativeAgentMotion.quickCurve.delay(NativeAgentMotion.standardDuration)),
                                            removal: .identity))
            }
            step(.older, "chevron.up", "Older match", "Older match (Return)")
            step(.newer, "chevron.down", "Newer match", "Newer match (Shift-Return)")
            ShellCloseGlyph(label: "Close find") { find.close() }
        }
        .padding(.leading, NativeAgentSpacing.md)
        .padding(.trailing, NativeAgentSpacing.xs)
        .frame(height: Self.height)
        .houseSurface(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in this conversation")
        .onChange(of: focused) { _, now in find.hasKeys = now }
        .onChange(of: find.focusAsked, initial: true) { _, asked in
            guard asked > 0 else { return }
            if focused { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
            else { DispatchQueue.main.async { focused = true } }
        }
        .onDisappear { find.hasKeys = false }
    }

    private func step(_ step: TranscriptFind.Step, _ symbol: String, _ label: String, _ help: String) -> some View {
        Button { find.step(step) } label: { Image(systemName: symbol).font(ShellType.glyph) }
            .buttonStyle(.shellGlyph)
            .disabled(!find.canStep)
            .help(help)
            .accessibilityLabel(label)
    }
}

private struct TranscriptFindPlace: ViewModifier {
    let find: TranscriptFind?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hudInk) private var hud

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            ZStack {
                if let find, find.isOpen {
                    HouseGlassContainer(spacing: 0) { TranscriptFindStrip(find: find) }
                        .frame(maxWidth: NativeAgentShellLayout.roomColumn)
                        .padding(.horizontal, hud ? ShellRadius.pane - ShellRadius.card : NativeAgentSpacing.md)
                        .padding(.top, hud ? ShellRadius.pane - ShellRadius.card : NativeAgentSpacing.sm)
                        .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .top))
                }
            }
        }
    }
}

extension View {
    func transcriptFind(_ find: TranscriptFind?) -> some View { modifier(TranscriptFindPlace(find: find)) }
}
