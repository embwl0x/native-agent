import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileDemandFacePage.swift` | On-demand page item and its navigation |

struct MobileDemandFacePage: View {
    let page: String
    let item: String
    @State private var pushed: MobileFaceDestination?
    @Environment(\.faceRouter) private var router
    private let sync = iCloudSyncEngine.shared

    var body: some View {
        AlivePage(title: title) {
            FaceItemView(item: item, door: door.scoped(to: item), reader: door, session: sync.pageSessions.page(page + "/" + item), leaf: { block in
                MobileFaceRows.leaf(block) { pushed = $0 }
            })
        }
        .navigationDestination(item: $pushed) { $0.view }
    }

    private var title: String {
        let link = "page:" + page + "/" + item
        if let row = sync.faces[page]?.face?.allRows.first(where: { $0.open == link || $0.id == item }) { return row.title }
        let cards = page == "desk" ? MobileDeskBoard.standingTable?.cards ?? [:] : [:]
        for case .object(let facts) in cards.values where facts["alias"]?.stringValue == item {
            if let title = facts["title"]?.stringValue { return title }
        }
        return sync.faces[page]?.face?.title ?? QuietToolPage.page(named: page)?.title ?? "On your Mac"
    }

    private var door: ClosureFaceDoor {
        MobileRemoteFaceDoor.make(page: page) { link in router.open(link) { pushed = $0 } }
    }
}
