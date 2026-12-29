import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileLocalFaceRows.swift` | Read-only rows using the local phone owner |

struct MobileLocalFaceRows: View {
    let face: PartFace
    let owner: any MobileLocalFaceOwner
    let session: FacePageSession
    var open: (String) -> Void = { _ in }

    var body: some View {
        FaceView(face: face, door: door, session: session)
    }

    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: open, waitingOn: owner.waitingOn,
                        read: { try await owner.readText($0) }, pageRead: { try await owner.readFace($0) }, perform: { _ in
            let failure = WireFailure(code: "local_page_read_only", message: "This page only reads this \(PhoneDevice.name)'s received copy.",
                                      cause: nil, effects: .none)
            return FaceActOutcome(failure: failure, effects: .none)
        })
    }
}
