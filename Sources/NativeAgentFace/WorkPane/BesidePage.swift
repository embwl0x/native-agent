import NativeAgentShared
import SwiftUI
// Blueprint: | `BesidePage.swift` | The page the agent works on, drawn beside the talk by the Work pane: a Desk item or a memory as its own reading, taken without opening it on the user's page and read again when that page changes; any other place as its page, brought to the item where the page draws it; Open goes to the place itself |

struct BesidePage: View {
    @State private var activityTarget: WorkDetailTarget?
    let place: BesidePlace
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var gone = false

    private var reading: (page: String, item: String)? {
        guard !gone, let item = place.item else { return nil }
        switch place.page {
        case "desk", "knowledge", "dreams": return (place.page, item)
        case "memories":
            if let target = MemoriesFaceTarget(row: item) { return target.reads ? (MemoryPage.reading, target.row) : nil }
            return ShellRailTab.match(item, page: .memories, layout: appModel.shellLayout) == nil
                ? (MemoryPage.reading, MemoriesFaceTarget.memory(item).row) : nil
        default: return nil
        }
    }

    var body: some View {
        let snapshot = appModel.face.slot(.page(place.page)).value(as: PartFaceSnapshot.self)
        let row = place.item.flatMap { item in snapshot?.drawnFace?.allRows.contains { $0.id == item } == true ? item : nil }
        VStack(alignment: .leading, spacing: 0) {
            Button("Open " + place.title) {
                MacFaceLinks.show(.init(page: place.page, item: reading?.item ?? row, session: nil, message: nil))
            }
            .buttonStyle(.shellPlain)
            .font(ShellType.label)
            .padding(.horizontal, WorkPane.inset.leading)
            .padding(.vertical, NativeAgentSpacing.xs)
            if let reading {
                let session = appModel.pageSessions.page("beside/" + reading.page + "/" + reading.item)
                FaceItemView(item: reading.item, revision: snapshot.map { String($0.sourceEpoch) }, door: appModel.pageDoor(page: reading.page, open: open),
                             session: session, leaf: { FacePageView.leaf($0) }, shows: reading.page == "desk" ? { Self.opened(in: $0) } : nil,
                             filters: false, frame: FacePageFrame()) { failure in
                    if failure != nil, session.collections.read(reading.item) == nil { gone = true }
                }
                .padding(.horizontal, WorkPane.inset.leading)
                .padding(.bottom, WorkPane.inset.bottom)
                .modifier(FaceObservation(demand: .key(.page(place.page))))
            } else {
                ShellPageSpace { FacePageView(page: place.page) }
                    .onChange(of: row, initial: true) { _, row in
                        if let row, !quietOffscreenRead { appModel.pageSessions.page(place.page).stand(on: row) }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .workDetail($activityTarget)
    }

    private static func opened(in face: PartFace) -> PartFace {
        var board: PartFace? = face
        return FacePageView.takeOpen(from: &board)?.face ?? face
    }

    private func open(_ link: String) { MacFaceLinks.open(link, appModel, card: $activityTarget) }
}
