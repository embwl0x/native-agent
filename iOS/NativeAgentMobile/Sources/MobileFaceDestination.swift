import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileFaceDestination.swift` | Typed destination and navigation within the phone page stack |

enum MobileFaceDestination: Hashable {
    case page(String)
    case table([String]?)
    case run(String)
    case document(page: String, item: String)
    case item(page: String, item: String)

    @MainActor init?(_ link: String) {
        guard case .page(let page, let item)? = FaceLink(link) else { return nil }
        let sync = iCloudSyncEngine.shared
        if page == "today", item == "inbox" || item == "approvals" {
            self = .page("inbox")
        } else if page == "diagnostics", item == nil {
            return nil
        } else if let item, page == "diagnostics", sync.runs.contains(where: { $0.id == item }) {
            self = .run(item)
        } else if let item, Self.isDocument(page: page, item: item, sync: sync) {
            self = .document(page: page, item: item)
        } else if let item, sync.faces[page] != nil {
            self = .item(page: page, item: item)
        } else if item == nil, sync.faces[page] != nil {
            self = .page(page)
        } else {
            return nil
        }
    }

    @MainActor private static func isDocument(page: String, item: String, sync: iCloudSyncEngine) -> Bool {
        if ["capabilities", "connectors", "diagnostics"].contains(page) { return true }
        if page == "memories", let target = MemoriesFaceTarget(row: item) {
            switch target {
            case .memory, .rejected: return true
            case .graph, .upkeep: return false
            }
        }
        return sync.faces[page]?.face?.sections.compactMap(\.block).contains { $0.key == item } == true
    }

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .page(let page): MobileFacePage(page: page)
        case .table(let ids): MobileTablePage(ids: ids)
        case .run(let id):
            if let run = iCloudSyncEngine.shared.runs.first(where: { $0.id == id }) { RunDetailView(run: run) }
        case .document(let page, let item):
            MobileDocumentPage(identity: [page, item], subject: .pageItem(page: page, item: item), title: item)
        case .item(let page, let item): MobileDemandFacePage(page: page, item: item)
        }
    }
}
