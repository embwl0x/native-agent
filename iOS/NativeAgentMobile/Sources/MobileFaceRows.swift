import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileFaceRows.swift` | Remote page rows and leaf rendering |

/// The shared renderer holds pending work and failures beside the row; accepted work survives navigation.
struct MobileFaceRows: View {
    let page: String
    let push: (MobileFaceDestination) -> Void
    @Environment(\.faceRouter) private var router
    private let sync = iCloudSyncEngine.shared
    private var session: FacePageSession { sync.pageSessions.page(page) }

    private var title: String { QuietToolPage.page(named: page)?.title ?? page }

    var body: some View {
        Group {
            if let snapshot = sync.faces[page] {
                FaceView(snapshot: snapshot, title: title, header: false, door: door, session: session, leaf: { leaf($0) }).id(page)
                    .onAppear { session.notice = { SystemToastCenter.shared.push(success: $0) } }
            } else {
                note(title + " has not arrived from your Mac yet.")
            }
        }
    }

    private func leaf(_ block: PartFace.Block) -> AnyView {
        if block.isTableSlice { return AnyView(MobileTableSlice(block: block, push: push)) }
        guard page == "desk", block.isStandingTable else {
            return AnyView(note(block.alt ?? PartFace.Block.updateNote))
        }
        return MobileDeskBoard.drawing(block, unavailable: "This table revision’s drawing is unavailable.") { document, table in
            MobileDeskBoard(document: document, table: table, push: push)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(AlivePalette.secondary).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func open(_ link: String) {
        if let destination = MobileFaceDestination(link) { push(destination) }
        else if let words = router.follow(link) { SystemToastCenter.shared.push(info: words) }
    }

    private var door: ClosureFaceDoor {
        MobileRemoteFaceDoor.make(page: page, open: open)
    }
}
