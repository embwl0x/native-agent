import SwiftUI
// Blueprint: | `FaceWaitingLine.swift` | The one line a face shows while it waits on a read, a document or an act: a small spinner, the words in the door's detail type and the quiet ink, and a Cancel when the wait can be stopped (held while cancelling), its spinner still while its page is hidden (`facePageStage`), all on one line where they fit and otherwise the words wrapping with Cancel beneath them, its words never cut; on the Mac Cancel is the face's quiet button, on the phone the automatic button at least 44 points tall, fired by a tap on its List row unless the row keeps its own taps |

struct FaceWaitingLine: View {
    let words: String
    var cancel: (() -> Void)? = nil
    var cancelLabel = "Cancel"
    var cancelling = false
    var rowTaps = true
    @Environment(\.faceStyle) private var style
    @Environment(\.facePageStage) private var pageStage
    private var pageShown: Bool { pageStage.shown }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: NativeAgentSpacing.sm) {
                spinner
                said.fixedSize()
                cancelButton
            }
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                HStack(alignment: .top, spacing: NativeAgentSpacing.sm) {
                    spinner
                    said.fixedSize(horizontal: false, vertical: true)
                }
                cancelButton
            }
        }
    }

    private var spinner: some View {
        ProgressView(value: pageShown ? nil : 0.0).progressViewStyle(.circular).controlSize(.small)
    }

    private var said: some View {
        Text(words).font(style.detail).foregroundStyle(.secondary)
    }

    @ViewBuilder private var cancelButton: some View {
        if let cancel {
            #if os(macOS)
            Button(cancelLabel, action: cancel).faceQuietButton().fixedSize().disabled(cancelling)
            #else
            let button = Button(action: cancel) {
                Text(cancelLabel).fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .disabled(cancelling)
            if rowTaps { button } else { button.buttonStyle(.plain) }
            #endif
        }
    }
}
