import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileDemandFacePage.swift` | On-demand page item and its navigation |

struct MobileDemandFacePage: View {
    let page: String
    let item: String
    @State private var arrived = false
    @State private var pushed: MobileFaceDestination?
    @Environment(\.faceRouter) private var router
    private let sync = iCloudSyncEngine.shared

    var body: some View {
        let preview = summary
        AlivePage(title: preview.title) {
            if !arrived, page == "desk", let line = preview.line {
                Text(line)
                    .font(.callout).foregroundStyle(AlivePalette.secondary)
            }
            FaceItemView(item: item, door: door.scoped(to: item), reader: door, session: sync.pageSessions.page(page + "/" + item), leaf: { block in
                MobileFaceRows.leaf(block) { pushed = $0 }
            }, onRead: { arrived = $0 == nil })
        }
        .navigationDestination(item: $pushed) { $0.view }
    }

    private var summary: (title: String, line: String?) {
        if page == "desk", item == PageFaceKey.madeList { return ("What I made", nil) }
        if page == "cognition", item == "proposals" { return ("Growth proposals", nil) }
        let link = "page:" + page + "/" + item
        if let row = sync.faces[page]?.face?.allRows.first(where: { $0.open == link || $0.id == item }) {
            return (row.title, [row.detail, row.value].compactMap { $0 }.joined(separator: " · ").trimmedNonEmpty)
        }
        let cards = page == "desk" ? MobileDeskBoard.standingTable?.cards ?? [:] : [:]
        for case .object(let facts) in cards.values where facts["alias"]?.stringValue == item {
            if let title = facts["title"]?.stringValue { return (title, facts["state"]?.stringValue) }
        }
        return (sync.faces[page]?.face?.title ?? QuietToolPage.page(named: page)?.title ?? "On your Mac", nil)
    }

    private var door: ClosureFaceDoor {
        MobileRemoteFaceDoor.make(page: page) { link in router.open(link) { pushed = $0 } }
    }
}
