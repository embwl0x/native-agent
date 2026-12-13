import SwiftUI
import NativeAgentShared
// Blueprint: | `FaceDictationObservation.swift` | Mounted dictation feed and delivery to the active input |

struct FaceDictationObservation: ViewModifier {
    let input: FaceVoiceInput
    func body(content: Content) -> some View {
        content.background { FaceDictationFeed(input: input) }
    }
}

private struct FaceDictationFeed: View {
    @Environment(AppModel.self) private var appModel
    let input: FaceVoiceInput
    var body: some View {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .modifier(FaceObservation(demand: input.operation.map { .key(.voice($0)) }))
            .onChange(of: input.operation.flatMap { appModel.face.slot(.voice($0)).value(as: VoiceFace.self) }, initial: true) { _, value in
                if let value { input.receive(value) }
            }
    }
}
