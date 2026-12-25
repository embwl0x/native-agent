import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+ProviderCommands.swift` | Provider presentation and commands over FaceClient |

@MainActor
extension AppModel {
    func performSlashBrain(_ route: ChatSlashCommandRoute, argument: String, session: String) async throws -> String {
        let pick = ChatChoicePick(route, argument)
        let choice = try await saveChoice(pick, in: session)
        return pick == nil ? "Chat model: " + choice.model : "Chat brain saved: " + choice.model + " / " + choice.reasoningEffort
    }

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
            _ = try await checkedFaceAct(.refresh(.panel(SidebarItem.providers.rawValue)))
            return true
        } catch { setFailureStatus(error, action: "read Providers"); return false }
    }
}
