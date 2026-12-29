import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileDocumentPage.swift` | Signed document demand and native reader mounting |

struct MobileDocumentPage<Identity: Hashable>: View {
    let identity: Identity
    let subject: DocumentSubject
    let title: String
    var body: some View {
        AlivePage(title: title, style: .pushed) {
            FaceDocumentReader(identity: identity, cancellationLabel: "Cancel waiting", waitingOn: "your Mac", presentation: { request in
                try await iCloudSyncEngine.shared.faceReadPresentation(.init(id: request.id, subject: subject, presentation: true))
            })
        }
    }
}
