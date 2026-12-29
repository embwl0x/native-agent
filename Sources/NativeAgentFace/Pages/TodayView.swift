import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `TodayView.swift` | Today's posted face and Activity destinations; opening the page starts no source reads |

enum ActivitySection: String, Sendable, Identifiable {
    case approvals
    case inbox
    case memoryProposals
    case cognitionProposals

    var id: String { rawValue }

    var sheetTitle: String {
        switch self {
        case .approvals: "Approvals and past decisions"
        case .inbox: "Inbox"
        case .memoryProposals: "Memories to look at"
        case .cognitionProposals: "Growth proposals"
        }
    }
}


struct TodayView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.facePageStage) private var stage
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var sheet: ActivitySection?

    var body: some View {
        FacePageView(page: "today", readsAlways: true, activity: openSection)
            .readingPieces(enabled: stage.shown && !quietOffscreenRead && sheet == nil) { appModel.sawNews($0) }
            .pageSheet(item: $sheet) { section in
                PageSheetHost(title: section.sheetTitle, onDone: { sheet = nil }) {
                    switch section {
                    case .approvals, .inbox: FacePageView(page: "inbox", approvals: section == .approvals)
                    case .cognitionProposals: CognitionProposalsView()
                    case .memoryProposals: EmptyView()
                    }
                }
            }
            .liveOnAppear {
                if let raw = appModel.pendingActivitySectionRaw {
                    appModel.pendingActivitySectionRaw = nil
                    if let section = ActivitySection(rawValue: raw) { openSection(section) }
                }
            }
            .onMessage(OpenActivitySectionRequest.self) { message in
                guard !quietOffscreenRead else { return }
                appModel.pendingActivitySectionRaw = nil
                openSection(message.section)
            }
            .onMessage(OpenActivityRootRequest.self) { _ in
                guard !quietOffscreenRead else { return }
                sheet = nil
            }
    }

    static func decisions(_ inbox: PartFace, waiting: WaitingFace) -> PartFace {
        let approvals = Set(waiting.matters.filter { $0.kind == .approval }.map(\.rowID))
        var face = inbox
        face.sections.removeAll { $0.id == "news" || $0.id == "went-wrong" }
        if waiting.isRead, let index = face.sections.firstIndex(where: { $0.id == "waiting" }) {
            face.sections[index].rows.removeAll { !approvals.contains($0.id) }
            if face.sections[index].rows.isEmpty, face.sections[index].footer == nil {
                face.sections[index].footer = waiting.issue ?? "No approvals are waiting on you."
            }
        }
        return face
    }

    private func openSection(_ section: ActivitySection) {
        guard section != .memoryProposals else { return }
        sheet = section
    }
}
