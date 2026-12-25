import SwiftUI
import NativeAgentShared
// Blueprint: | `FaceDictationObservation.swift` | Mounted dictation feed and delivery to the active input; dictation ends, its words kept, when the body has gone |

struct FaceDictationObservation: ViewModifier {
    let draft: ChatComposerDraft
    let owner: UUID
    func body(content: Content) -> some View {
        content.background {
            if draft.ownsDictation(owner) { FaceDictationFeed(draft: draft) }
        }
    }
}

private struct FaceDictationFeed: View {
    @Environment(AppModel.self) private var appModel
    let draft: ChatComposerDraft
    var body: some View {
        let input = draft.voiceInput
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .modifier(FaceObservation(demand: input.operation.map { .key(.voice($0)) }))
            .onChange(of: input.operation.flatMap { appModel.face.slot(.voice($0)).value(as: VoiceFace.self) }, initial: true) { _, value in
                if let value { draft.receiveDictation(value) }
            }
            .onChange(of: appModel.client.bodyLeft) { _, left in if left { draft.endDictation() } }
    }
}
