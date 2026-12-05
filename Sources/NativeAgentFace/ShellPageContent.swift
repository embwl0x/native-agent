import SwiftUI
import NativeAgentShared
// Blueprint: | `ShellPageContent.swift` | Page drawing for shell destinations |

struct ShellPageContent: View {
    let item: SidebarItem
    var ownPage: String? = nil
    @Environment(AppModel.self) private var appModel

    private func reading(_ item: SidebarItem) -> Bool { appModel.panelIsReading(item) }

    var body: some View {
        switch SidebarItem.shellHome(for: item)?.parent ?? item {
        case .chat: ChatView()
        case .activity: TodayView()
        case .inboxPolicy: FacePageView(page: "inbox")
        case .bots: FacePageView(page: "bots", isReading: reading(.bots))
        case .memories: FacePageView(page: "memories").modifier(MemoriesFaceNavigation())
        case .desk: FacePageView(page: "desk").modifier(DeskFaceEditors())
        case .personality: FacePageView(page: "personality").personalityDestinations()
        case .providers: FacePageView(page: "providers", isReading: reading(.providers))
        case .trust: FacePageView(page: "trust")
        case .connectors: FacePageView(page: "connectors", isReading: reading(.connectors))
        case .capabilities: FacePageView(page: "capabilities", isReading: reading(.capabilities))
        case .settings: FacePageView(page: "settings")
        case .diagnostics: DiagnosticsRailPage()
        case .ownPage:
            if let ownPage { FacePageView(page: ownPage) }
        case .knowledge, .dreams, .cognition, .inspector:
            EmptyView()  // never reached: shellHome draws a tab's page
        }
    }
}
