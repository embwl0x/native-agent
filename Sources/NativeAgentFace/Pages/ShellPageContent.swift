import SwiftUI
import NativeAgentShared
// Blueprint: | `ShellPageContent.swift` | Page drawing for shell destinations |

struct ShellPageContent: View {
    let item: SidebarItem
    var ownPage: String? = nil

    var body: some View {
        switch SidebarItem.shellHome(for: item)?.parent ?? item {
        case .chat: ChatView()
        case .activity: TodayView()
        case .inboxPolicy: FacePageView(page: "inbox")
        case .bots: FacePageView(page: "bots", reading: .bots)
        case .memories: FacePageView(page: "memories").modifier(MemoriesFaceNavigation())
        case .desk: FacePageView(page: "desk").modifier(DeskFaceEditors())
        case .personality: FacePageView(page: "personality").personalityDestinations()
        case .providers: FacePageView(page: "providers", reading: .providers).environment(\.faceAsksMarkWaiting, true)
        case .trust: FacePageView(page: "trust")
        case .connectors: FacePageView(page: "connectors", reading: .connectors)
        case .capabilities: FacePageView(page: "capabilities", reading: .capabilities)
        case .settings: FacePageView(page: "settings")
        case .diagnostics: DiagnosticsRailPage()
        case .ownPage:
            if let ownPage { FacePageView(page: ownPage) }
        case .knowledge, .dreams, .cognition, .inspector:
            EmptyView()
        }
    }
}
