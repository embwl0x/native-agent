import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `DreamsView.swift` | Shared diary selection kept by the page's session, owner-held entry demands and the diary's checked cycle levers |

struct DreamsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var offscreen
    private var session: FacePageSession { appModel.pageSessions.page("dreams") }
    private var snapshot: PartFaceSnapshot? { appModel.face.slot(.page("dreams")).value(as: PartFaceSnapshot.self) }

    var body: some View {
        let face = snapshot.flatMap(presentation)
        FaceSelectionView(snapshot: face == nil ? snapshot : nil, drawn: face, title: "Dreams", header: true, session: session,
            door: appModel.pageDoor(page: "dreams", open: open), page: "dreams",
            frame: FacePageFrame(lead: snapshot == nil ? AnyView(FaceReadStatus(state: .waiting(on: "my dream diary"))) : nil)) { item, _ in
            AnyView(FaceItemView(item: item, revision: face?.sections.first(where: { $0.id == "entries" })?.revision,
                door: appModel.pageDoor(page: "dreams/" + item, open: open),
                reader: appModel.pageDoor(page: "dreams", open: open),
                session: appModel.pageSessions.page("dreams/" + item), frame: FacePageFrame()))
        }
        .faceObservation(.key(.page("dreams")))
        .onChange(of: appModel.pendingPaletteDestination, initial: true) { _, destination in
            guard !offscreen, case .dream(let date)? = destination else { return }
            session.open = date
            appModel.pendingPaletteDestination = nil
        }
        .navigationTitle("Dreams")
    }

    private func presentation(_ snapshot: PartFaceSnapshot) -> PartFace? {
        guard var face = snapshot.drawnFace else { return nil }
        face.sections += snapshot.levers ?? []
        return face
    }

    private func open(_ link: String) {
        if case .page("dreams", let item?)? = FaceLink(link) { session.open = item }
        else if case .dream(let date)? = FaceLink(link) { session.open = date }
    }
}
