import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+ProviderCommands.swift` | Provider presentation and commands over FaceClient |

@MainActor
extension AppModel {
    var providerSettingsIssue: String? {
        face.slot(.settings).select("providers.issue", as: SettingsFace.self) { $0?.providers.error }
    }

    var providerAccounts: [ProviderInfo] {
        face.slot(.settings).select("providers.accounts", as: SettingsFace.self) { $0?.providers.snapshot?.providers } ?? []
    }

    var providerReadiness: ProviderSettingsFace.Readiness {
        face.slot(.settings).select("providers.readiness", as: SettingsFace.self) { $0?.providers.readiness } ?? .loading
    }

    var displayedChatModel: String {
        face.slot(.settings).select("providers.chatModel", as: SettingsFace.self) { $0?.providers.chatChoice?.model } ?? ""
    }

    var displayedChatProvider: String {
        face.slot(.settings).select("providers.chatProvider", as: SettingsFace.self) { $0?.providers.chatChoice?.provider } ?? ""
    }

    var providerSavingChatBrain: Bool {
        face.slot(.settings).select("providers.savingChatBrain", as: SettingsFace.self) { $0?.providers.isSavingChatBrain } == true
    }


    @discardableResult
    func loadProvidersForChat() async -> Bool {
        do {
            try await checkedFaceAct(.refresh(.panel(SidebarItem.providers.rawValue))).checkedAcknowledgement()
            return true
        } catch { setFailureStatus(error, action: "read Providers"); return false }
    }
}
