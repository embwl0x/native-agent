import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `MacWorkOverviewDetail.swift` | Shared work facts and document body; an approval or an Inbox matter is its own Inbox row with its answers |

struct WorkDetailTarget: Identifiable {
    let reference: WorkOverviewReference
    var id: String { reference.kind.rawValue + ":" + reference.id }
}

extension View {
    func workDetail(_ target: Binding<WorkDetailTarget?>) -> some View {
        pageSheet(item: target) { item in
            MacWorkOverviewDetail(reference: item.reference) { target.wrappedValue = nil }
        }
    }
}

struct MacWorkOverviewDetail: View {
    @Environment(AppModel.self) private var appModel
    let reference: WorkOverviewReference
    let onDone: () -> Void
    private var key: FaceKey { .workDetail(kind: reference.kind.rawValue, id: reference.id) }
    private var detail: WorkDetailFace? { appModel.face.slot(key).value(as: WorkDetailFace.self) }
    private var matter: WaitingMatter? { appModel.waitingList.matter(reference.id) }

    var body: some View {
        PageSheetHost(title: matter?.title ?? detail?.title, onDone: onDone) {
            if [.approval, .inbox].contains(reference.kind) {
                FacePageView(page: "inbox", rowID: matter?.rowID ?? reference.id)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                        FaceReadStatus(state: detail?.state)
                        if let detail, let text = detail.text {
                            FaceDocumentContent(text: text, rows: facts(detail))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(NativeAgentSpacing.lg)
                }
            }
        }.modifier(FaceObservation(demand: .key(key)))
    }

    private func facts(_ detail: WorkDetailFace) -> [PartFace.Row] {
        var rows: [PartFace.Row] = []
        if let status = detail.status { rows.append(.init(id: "status", title: "Status", value: status)) }
        if let location = detail.location { rows.append(.init(id: "location", title: "Location", value: location)) }
        if let date = detail.sourceDate { rows.append(.init(id: "date", title: "Source updated", value: date.formatted())) }
        return rows
    }
}
