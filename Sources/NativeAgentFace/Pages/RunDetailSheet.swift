import SwiftUI
import NativeAgentShared
// Blueprint: | `RunDetailSheet.swift` | Saved run detail uses the shared document demand and TextKit renderer |

struct RunDetailSheet: View {
    let run: RunRecord
    @SheetDismiss private var dismiss
    @Environment(AppModel.self) private var appModel

    var body: some View {
        PageSheetHost(title: "Run detail", onDone: { dismiss() }) {
            FaceDocumentReader(identity: run, presentation: { _ in try await appModel.documentPresentation(.run(run.id)) }).padding(NativeAgentSpacing.lg)
                .scrollsInPlace()
        }
    }
}
