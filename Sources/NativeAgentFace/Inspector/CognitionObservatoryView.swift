import SwiftUI
import NativeAgentShared
// Blueprint: | `CognitionObservatoryView.swift` | Shared cognition page, context and Desk evidence with retained user commands |

struct CognitionObservatoryView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.pageHeadScrolls) private var headScrolls
    @State private var feedback: String?
    @State private var activityTarget: WorkDetailTarget?
    private var session: FacePageSession { appModel.pageSessions.page("cognition") }
    private var snapshot: PartFaceSnapshot? { appModel.face.slot(.page("cognition")).value(as: PartFaceSnapshot.self) }

    var body: some View {
        let face = snapshot?.status == .ready ? snapshot?.face : nil
        let header = AlivePageHeader(title: face?.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Cognition", line: face?.line, wrapsLine: true)
        VStack(alignment: .leading, spacing: AliveMetrics.sectionSpacing) {
            if !headScrolls { header.pageColumn() }
            ScrollView {
                VStack(alignment: .leading, spacing: AliveMetrics.sectionSpacing) {
                    if headScrolls { header }
                    if let snapshot {
                        FaceView(snapshot: snapshot, title: "Cognition", header: false,
                                 door: appModel.pageDoor(page: "cognition", open: open), session: session)
                    } else { FaceReadStatus(state: .waiting(on: "cognition")) }
                    if let feedback { Text(feedback).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
                    ContextFlowObservatoryPanel()
                    DeskDebugPanels(agentDisplayName: appModel.agentDisplayName)
                }
                .padding(.bottom, quietOffscreenRead ? NativeAgentSpacing.section : NativeAgentSpacing.pageTop)
                .pageColumn()
            }
            .pageRoom()
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: [.top, .bottom])
        }
        .padding(.top, headScrolls ? NativeAgentSpacing.sm : TodayMetrics.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .faceObservation(.key(.page("cognition")))
        .workDetail($activityTarget)
    }

    private func open(_ link: String) {
        feedback = nil
        Task {
            do { _ = try await MacFaceLinks.follow(link, appModel: appModel) { activityTarget = WorkDetailTarget(reference: $0) } }
            catch { feedback = error.localizedDescription }
        }
    }
}
