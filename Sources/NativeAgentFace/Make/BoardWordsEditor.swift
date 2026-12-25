import NativeAgentShared
import SwiftUI
// Blueprint: | `BoardWordsEditor.swift` | The words of one board card being written in place: Return or leaving it keeps them, Escape lets them go; it can be told to settle from outside (`opens`) before something is done with the board |

struct BoardWordsEditor: View {
    let text: String
    let font: Font
    var table = false
    var scale: CGFloat = 1
    var keepOnEscape = false
    var opens: ((() -> Void)?) -> Void = { _ in }
    let end: (String?, String) -> Void
    @State private var draft = ""
    @State private var opening = ""
    @State private var ended = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if table {
                TextEditor(text: $draft).textEditorStyle(.plain).scrollContentBackground(.hidden)
                    .onKeyPress(.return, phases: [.down, .repeat]) { key in
                        if key.modifiers.contains(.shift) { return .ignored }
                        settle(draft); return .handled
                    }
                    .padding(.horizontal, 12 * scale).padding(.vertical, 8 * scale)
            } else { TextField("", text: $draft, axis: .vertical).textFieldStyle(.plain) }
        }
            .faceInput()
            .font(font)
            .focused($focused)
            .frame(maxWidth: .infinity, maxHeight: table ? .infinity : nil, alignment: .topLeading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if table { focused = true } })
            .onSubmit { settle(draft) }
            .onKeyPress(.escape) {
                settle(keepOnEscape ? draft : nil)
                return .handled
            }
            .onExitCommand { settle(keepOnEscape ? draft : nil) }
            .onChange(of: focused) { _, now in if !now { settle(draft) } }
            .onAppear {
                opening = text
                draft = opening
                opens { settle(draft) }
                DispatchQueue.main.async { focused = true }
            }
            .onDisappear { if !table { settle(draft) } }
    }

    private func settle(_ words: String?) {
        guard !ended else { return }
        ended = true
        opens(nil)
        end(words == opening ? nil : words, opening)
    }
}
