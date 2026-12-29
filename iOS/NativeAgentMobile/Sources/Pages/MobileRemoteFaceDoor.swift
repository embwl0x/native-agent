import Foundation
import NativeAgentShared
// Blueprint: | `MobileRemoteFaceDoor.swift` | Phone page reading, release and action dispatch |

@MainActor enum MobileRemoteFaceDoor {
    static func make(page: String, open: @escaping (String) -> Void) -> ClosureFaceDoor {
        let sync = iCloudSyncEngine.shared
        return ClosureFaceDoor(open: open, cancellationLabel: "Cancel waiting", waitingOn: "your Mac", read: { request in
            try await sync.faceRead(.init(id: request.id, subject: .pageItem(page: page, item: request.key),
                                         expectedCall: request.expectedCall, revision: request.revision, textOnly: true, presentation: false))
        }, pageRead: { try await sync.faceReadFace(page: page, request: $0).reachable }, releaseFace: { request in
            do { try await sync.releaseFaceRead(page: page, request: request) }
            catch { sync.syncError = "The Mac page demand could not be released: " + TurnSecretRedactor.redactDisplayText(error.localizedDescription) }
        }, scope: { item in make(page: page + "/" + item, open: open) },
           perform: { await sync.faceOutcome(page: page, submission: $0) })
    }
}
