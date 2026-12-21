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
        AlivePage(title: item) {
            FaceItemView(item: item, door: door.scoped(to: item), reader: door, session: sync.pageSessions.page(page + "/" + item), leaf: { block in
                if block.isTableSlice { AnyView(MobileTableSlice(block: block) { pushed = $0 }) }
                else { AnyView(Text(block.alt ?? PartFace.Block.updateNote).foregroundStyle(AlivePalette.secondary)) }
            })
        }
        .navigationDestination(item: $pushed) { $0.view }
    }

    private var door: ClosureFaceDoor {
        MobileRemoteFaceDoor.make(page: page) { link in
            if let target = MobileFaceDestination(link) { pushed = target }
            else if let words = router.follow(link) { SystemToastCenter.shared.push(info: words) }
        }
    }
}
