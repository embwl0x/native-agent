import NativeAgentShared
import SwiftUI
// Blueprint: | `ComposerLatest.swift` | `ComposerLatest`: the way back to the newest words, an arrow in the composer's own row, so nothing lies over the text; there while the reader is off the end and the turn's line does not ride, and it bounces when a new message lands |

struct ComposerLatest: View {
    let transcript: TranscriptDocumentHandle
    let session: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shows = !transcript.isAtEnd && !transcript.turnLineRides
        ZStack {
            if shows {
                Button { transcript.goToLatest() } label: {
                    Image(systemName: "arrow.down")
                        .font(ShellType.bodyMedium)
                        .symbolEffect(
                            .bounce,
                            options: .nonRepeating,
                            value: reduceMotion ? nil : appModel.face.slot(.conversation(session: session))
                                .select("latest", as: ConversationFace.self) { $0?.said?.message }
                        )
                        .frame(width: NativeAgentShellLayout.glyphButtonSize, height: NativeAgentShellLayout.glyphButtonSize)
                }
                .buttonStyle(.shellGlyph)
                .help("Jump to latest message")
                .accessibilityLabel("Jump to latest message")
                .accessibilityIdentifier("chat.latest")
                .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.popCurve, reduceMotion: reduceMotion), value: shows)
        .id(ObjectIdentifier(transcript))
    }
}
