import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileFaceRow.swift` | Phone row rendering and link handling |

struct MobileFaceRow: View {
    let page: String
    let row: PartFace.Row
    @Environment(\.faceRouter) private var router
    private let sync = iCloudSyncEngine.shared
    private var session: FacePageSession { sync.pageSessions.page(page) }

    var body: some View {
        FaceView(face: PartFace(sections: [.init(id: row.id, style: .list, rows: [row])]), door: door, session: session)
            .id(page + "/" + row.id)
            .buttonStyle(.borderless).pickerStyle(.menu)
            .faceList(false)
            .phoneFaceStyle()
            .onAppear { session.notice = { SystemToastCenter.shared.push(success: $0) } }
    }

    private var door: ClosureFaceDoor {
        MobileRemoteFaceDoor.make(page: page, open: { link in
            if let words = router.follow(link) { SystemToastCenter.shared.push(info: words) }
        })
    }
}
