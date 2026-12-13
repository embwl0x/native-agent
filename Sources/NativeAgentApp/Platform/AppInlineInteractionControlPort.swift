import BodyRuntime
import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `AppInlineInteractionControlPort.swift` | Control resolution and checked credential and capability requests |

@MainActor
struct AppInlineInteractionControlPort: InlineInteractionControlPort {
    let appModel: AppModel
    var renderer: UUID? = nil
    var screenCaptureEnabled: Bool { appModel.engine.trust.policy?.multimodalPolicy?.screen_capture == true }
    var chromeControlEnabled: Bool { appModel.engine.trust.policy?.chromeControlPolicy?.enabled == true }
    var fullMacGrantIsActive: Bool {
        appModel.engine.trust.policy.map(TrustAccessModeCapabilityCatalog.fullMacGrantIsActive) == true
    }
    func enableChromeControl() async { await appModel.saveChromeControlEnabled(true) }
    func setUpChromeControl(turn: Turn) async -> String? {
        do {
            _ = try await ChromeExtensionFolder.setUp(turn: turn, context: .init(dataRoot: appModel.engine.dataRoot))
            return nil
        }
        catch { return ChromeExtensionFolder.setupMessage(error) }
    }

    func saveConnectorCredentials(connector: String, values: [String: String], dataRoot: URL) async -> (error: String?, note: String?) {
        let connector = ConnectorSetup.canonicalID(connector)
        let outcome = await NativeOAuthFlow.saveInlineConnector(
            connector: connector,
            service: { InlineInteractionRegistry.connectorDisplayName(connector, dataRoot: dataRoot) },
            values: values, dataRoot: dataRoot,
            restartSlack: { _ = await NativeAgentEngine.restartBackgroundLoop(id: "slack_socket_mode") },
            validateTelegramToken: { TelegramFacade.tokenValidationMessage(for: $0) },
            configureTelegram: { token, chats, users, requireMention in
                try await TelegramFacade(dataRoot: dataRoot).configureTelegram(
                    token: token, allowedChatIds: chats, allowedUserIds: users, requireMention: requireMention,
                    model: "", reasoningEffort: "", enabled: true,
                    restartPollLoop: { _ = await NativeAgentEngine.restartBackgroundLoop(id: "telegram_poll") }
                )
            },
            refreshTelegram: { _ = await appModel.refreshTelegram() },
            sendTelegramTestReply: { _ = try await TelegramFacade(dataRoot: dataRoot).sendTelegramTestReply(
                chatId: $0,
                manager: appModel.backgroundLoopsManager) },
            refresh: { await appModel.refreshForSidebarItem(.connectors) }
        )
        switch outcome {
        case .saveFailed(let reason):
            return (error: reason, note: nil)
        case .slackSaved:
            return (error: nil, note: "token checked with Slack")
        case .telegramSaved(let username, .notAttempted):
            return (error: nil, note: "@\(username) verified. Add an allowed chat ID to receive messages.")
        case .telegramSaved(let username, .sent):
            return (error: nil, note: "@\(username) verified, test reply sent")
        case .telegramSaved(_, .unconfirmed):
            return (error: "Telegram bot token saved. Test reply could not be confirmed.", note: nil)
        }
    }

    func openProviderEntry(provider: String, dataRoot: URL) async throws {
        guard appModel.engine.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL else {
            throw PartCallError(code: "mac_required", message: "Open this account's protected entry on its Mac.")
        }
        _ = try await appModel.engine.signInProviderFace(provider, renderer: renderer)
    }

    func grantMacControlCategories(_ categories: [String], dataRoot: URL, logTag: String) async {
        await AppToolExecutor.applyMacControlCategoryGrant(categories, appModel: AppQuietSettingsHost(appModel),
            dataRoot: dataRoot, logTag: logTag)
    }

    func grantCapabilityFlag(policyKey: String, dataRoot: URL, logTag: String) async {
        await AppToolExecutor.applyCapabilityFlagGrant(policyKey: policyKey, appModel: AppQuietSettingsHost(appModel),
            dataRoot: dataRoot, logTag: logTag, requireFullMac: false)
    }

    func saveProviderGroupSelection(group: ProviderSurfaceGroup, providerID: String?, model: String) async throws {
        _ = try await appModel.engine.saveProviderGroupSelection(group: group, providerID: providerID, model: model)
    }
}
