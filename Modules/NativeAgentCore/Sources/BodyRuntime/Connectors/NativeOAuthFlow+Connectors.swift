import ProviderRouting
import Foundation
import PersistenceCore
// Blueprint: | `NativeOAuthFlow+Connectors.swift` | `NativeOAuthFlow`: `saveInlineConnector`, a connector card's token save (Slack, Telegram) |

extension NativeOAuthFlow {
    @MainActor
    public static func saveInlineConnector(
        connector: String, service: @MainActor () -> String, values: [String: String], dataRoot: URL,
        restartSlack: @MainActor () async -> Void,
        validateTelegramToken: @MainActor (String) -> String?,
        configureTelegram: @MainActor (String, [String], [String], Bool) async throws -> Void,
        refreshTelegram: @MainActor () async -> Void,
        sendTelegramTestReply: @MainActor (String) async throws -> Void,
        refresh: @MainActor () async -> Void
    ) async -> InlineSetupOutcome {
        func value(_ id: String) -> String {
            (values[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func ids(_ raw: String) -> [String] {
            raw.split { $0 == "," || $0 == ";" || $0.isWhitespace }.map(String.init)
        }
        func failureReason(_ raw: String) -> String {
            inlineSetupFailureReason(raw, service: service(), typed: Array(values.values))
        }
        func saveTelegram(token: String, chatID: String) async -> InlineSetupOutcome {
            if let problem = validateTelegramToken(token) {
                return .saveFailed(problem)
            }
            let username: String
            do {
                username = try await TelegramPollLoop.defaultFetchBotUsername(token)
            } catch {
                return .saveFailed("Telegram didn't accept that bot token: \(error.localizedDescription)")
            }
            let existing: TelegramConfig?
            do { existing = try TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false) }
            catch { return .saveFailed(error.localizedDescription) }
            var chats = (existing?.allowedChatIds ?? []).map(String.init)
            if !chatID.isEmpty, !chats.contains(chatID) { chats.append(chatID) }
            let users = (existing?.allowedUserIds ?? []).map(String.init)
            do {
                try await configureTelegram(token, chats, users, existing?.requireMention ?? true)
            } catch {
                return .saveFailed(error.localizedDescription)
            }
            await refreshTelegram()
            guard let target = chatID.isEmpty ? (chats.first ?? users.first) : chatID else {
                return .telegramSaved(username: username, testReply: .notAttempted)
            }
            do {
                try await sendTelegramTestReply(target)
                return .telegramSaved(username: username, testReply: .sent)
            } catch {
                _ = failureReason("Telegram test reply could not be confirmed: \(error.localizedDescription)")
                return .telegramSaved(username: username, testReply: .unconfirmed)
            }
        }

        let token = value("token")
        let outcome: InlineSetupOutcome
        switch connector {
        case "slack":
            let appToken = value("app_token")
            let result = await NativeOAuthFlow.saveSlackToken(
                token,
                appToken: appToken.isEmpty ? nil : appToken,
                allowedChannelIds: Set(ids(value("allowed_channels"))),
                allowedUserIds: Set(ids(value("allowed_users"))),
                dataRoot: dataRoot
            )
            if result.ok {
                await restartSlack()
                outcome = .slackSaved
            } else {
                outcome = .saveFailed(result.error ?? "Slack rejected the token.")
            }
        case "telegram":
            outcome = await saveTelegram(token: token, chatID: value("allowed_chat_id"))
        default:
            outcome = .saveFailed("This card can't set up \(connector). Use Open full setup.")
        }
        await refresh()
        if case .saveFailed(let raw) = outcome { return .saveFailed(failureReason(raw)) }
        return outcome
    }
}
