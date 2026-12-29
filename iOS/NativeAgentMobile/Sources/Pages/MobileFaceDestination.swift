import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileFaceDestination.swift` | Typed destination and navigation within the phone page stack |

enum MobileFaceDestination: Hashable {
    case page(String)
    case table([String]?)
    case run(String)
    case document(page: String, item: String)
    case item(page: String, item: String)
    case row(page: String, row: String)
    case agent(String)

    var page: String {
        switch self {
        case .page(let page), .document(let page, _), .item(let page, _), .row(let page, _): page
        case .table: "desk"
        case .run: "diagnostics"
        case .agent: "home"
        }
    }

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .page("today"): ActivityView()
        case .page(let page): MobileFacePage(page: page)
        case .table(let ids): MobileTablePage(ids: ids)
        case .run(let id):
            if let run = iCloudSyncEngine.shared.runs.first(where: { $0.id == id }) { RunDetailView(run: run) }
        case .document(let page, let item):
            MobileDocumentPage(identity: [page, item], subject: .opened(page: page, item: item),
                               title: page == "bots" && DocumentSubject.helperRun(item) != nil ? "Helper run" : item)
        case .item(let page, let item): MobileDemandFacePage(page: page, item: item)
        case .row(let page, let row): MobileRowPage(page: page, row: row)
        case .agent(let id): MobileAgentThreadView(id: id)
        }
    }
}
