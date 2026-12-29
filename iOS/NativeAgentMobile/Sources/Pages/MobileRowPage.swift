import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileRowPage.swift` | One row of a page opened by itself, with its own actions, for an alert or a link that names it |

struct MobileRowPage: View {
    let page: String
    let row: String
    @State private var pushed: MobileFaceDestination?
    @Environment(\.faceRouter) private var router
    private let sync = iCloudSyncEngine.shared
    private var session: FacePageSession { sync.pageSessions.page(page) }

    var body: some View {
        let found = PhoneDestinations.row(row, page: page)
        let home = QuietToolPage.title(of: page)
        AlivePage(title: found?.row.title ?? home) {
            if let found {
                FaceView(face: PartFace(sections: [.init(id: found.section.id, style: .list, rows: [found.row.reachable])]), door: door, session: session)
                    .id(page + "/" + row)
                    .onChange(of: PhoneDestinations.shared.pending?.id, initial: true) { if page == "inbox" { PhoneDestinations.shared.showedRow(row) } }
            } else {
                Text("This is no longer on \(home).").font(.callout).foregroundStyle(AlivePalette.secondary)
            }
        }
        .navigationDestination(item: $pushed) { $0.view }
        .refreshable { await sync.refreshPages() }
    }

    private var door: ClosureFaceDoor {
        MobileRemoteFaceDoor.make(page: page) { link in router.open(link) { pushed = $0 } }
    }
}
