import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileFaceRows.swift` | Remote page rows, a row that only the Mac can open drawn as words, and the table and pieces of a page at their small size |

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
                FaceView(snapshot: snapshot, drawn: snapshot.drawnFace?.reachable, title: title, header: false, door: door, session: session,
                         leaf: { Self.leaf($0, push: push) }).id(page)
                    .onAppear { session.notice = { SystemToastCenter.shared.push(success: $0) } }
            } else {
                Self.note(title + " has not arrived from your Mac yet.")
            }
        }
    }

    static func leaf(_ block: PartFace.Block, push: @escaping (MobileFaceDestination) -> Void) -> AnyView {
        if block.isTableSlice || block.isStandingTable { return AnyView(MobileTableSlice(block: block, push: push)) }
        if let piece = MadePieceLeaf(block) { return AnyView(piece) }
        return AnyView(note(block.alt ?? PartFace.Block.updateNote))
    }

    private static func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(AlivePalette.secondary).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var door: ClosureFaceDoor {
        MobileRemoteFaceDoor.make(page: page) { router.open($0, push: push) }
    }
}
