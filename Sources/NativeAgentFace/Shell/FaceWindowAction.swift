import Foundation
import NativeAgentShared
// Blueprint: | `FaceWindowAction.swift` | Window commands retain ordered, checked requests through their mounted scene |

struct FaceWindowAction: Identifiable {
    struct Issue: Identifiable {
        let id: UUID
        let message: String
    }

    enum Operation {
        case browser
        case updates
        case settings(SidebarItem, tab: String?)

        var words: String {
            switch self {
            case .browser: "open the browser"
            case .updates: "check for updates"
            case .settings: "open Settings"
            }
        }
    }

    let id = UUID()
    let operation: Operation

    @MainActor func perform(_ appModel: AppModel) async throws {
        try Task.checkCancellation()
        switch operation {
        case .browser: try await appModel.client.act(.openBrowser).checkedAcknowledgement()
        case .updates: try await appModel.client.act(.requestUpdate(.check)).checkedAcknowledgement()
        case .settings(let item, let tab): try SettingsLink.route(item, tab: tab)
        }
    }
}

@MainActor
extension AppModel {
    func enqueueWindowAction(_ operation: FaceWindowAction.Operation) {
        windowActions.append(.init(operation: operation))
        ApplicationLifetime.shared.activateMainWindow()
    }
}
